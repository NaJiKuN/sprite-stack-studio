@tool
class_name VoxelTerrainCanvas2D
extends Node2D

## VoxelStack Studio v1.5.8 — Single-Draw-Call 2D Voxel Terrain Renderer.
## Renders an entire `vsmap/1` heightfield with 360° camera parity to `SpriteStack2D`,
## vertical cliff side-walls with 1-step bisection, rotated `NORMAL` for Godot 4.4
## `PointLight2D`, live craters with local topological river flooding, and foreground
## cliff occlusion sync for `SpriteStack2D` units.
##
## Architecture: `0` child nodes, `0` manual RenderingServer RIDs, `1` Draw Call (`draw_rect`).

const Q10_SCALE: int = 1024
const NO_WATER_Z: float = -900.0
const SHADER_PATH := "res://voxel_terrain_canvas2d.gdshader"
const VST2D_SCHEMA: String = "vst2d/1"
const MAX_STATE_JSON_BYTES: int = 262144
const MAX_CRATERS: int = 64
const MAX_UNITS: int = 128
const MAX_WORLD_COORD: float = 8192.0
const MAX_CRATER_RADIUS_VOX: float = 512.0
const MAX_CRATER_DEPTH_VOX: float = 256.0
const MAX_CRATER_RIM_VOX: float = 64.0
const MAX_POINT_LIGHTS: int = 16
const MAX_Z_COORD: float = 512.0
const MAX_POINT_LIGHT_RADIUS_VOX: float = 512.0
const MAX_POINT_LIGHT_INTENSITY: float = 4.0
const MAX_TACTICAL_RINGS: int = 16
const MAX_RING_WIDTH_VOX: float = 32.0
const PYR_B1: int = 8
const PYR_B2: int = 4 # 4 L1 blocks = 32 cells
const PYR_MARGIN: float = 0.05

# v1.7.0 C2: Unified Searchlights, Tactical Waves & Chroma-Preserving VPL constants
const MAX_SEARCHLIGHTS: int = 4
const SEARCHLIGHT_STATIC: int = 0
const SEARCHLIGHT_SWEEP: int = 1
const SEARCHLIGHT_CIRCLE: int = 2
const SEARCHLIGHT_FOLLOW: int = 3
const MAX_SEARCHLIGHT_RANGE_VOX: float = 512.0
const MAX_SEARCHLIGHT_INTENSITY: float = 4.0
const MAX_SEARCHLIGHT_ORBIT_VOX: float = 512.0
const MAX_TACTICAL_WAVES: int = 4
const TACTICAL_WAVE_SONIC: int = 1
const TACTICAL_WAVE_LASER: int = 2
const DEFAULT_VPL_LIGHT_STEPS: int = 0

# v1.6.4 W1: Enhanced water defaults (single source of truth for exports, export omission, & import reset)
const DEFAULT_WATER_ENHANCED: bool = false
const DEFAULT_WATER_LAYERS_MASK: int = 63
const DEFAULT_WATER_QUANTIZE_LEVELS: float = 8.0
const DEFAULT_CAUSTICS_STRENGTH: float = 0.32
const DEFAULT_RIPPLE_STRENGTH: float = 0.55
const DEFAULT_SHORE_FOAM_RINGS: float = 3.0
const DEFAULT_BED_REFRACTION_STRENGTH: float = 0.45
const DEFAULT_WATER_WAVE_AMP: float = 0.45
const DEFAULT_WAKE_TRAIL_BUDGET: int = 64

# v1.6.4 W3: Sailed-path turning wake manager constants
const WAKE_MAX_ACTIVE: int = 8
const WAKE_RESERVED_SLOTS: int = 2
const WAKE_MAX_TRAIL_PTS: int = 128
const WAKE_FADE_SEC: float = 0.25
const WAKE_TRAIL_LIFETIME_SEC: float = 9.0
const DEFAULT_WAKE_TRAIL_SPACING_VOX: float = 0.50
const DEFAULT_WAKE_TRAIL_LIFETIME_SEC: float = 9.0
const WATER_STATE_KEYS: PackedStringArray = [
	"enhanced",
	"layers_mask",
	"quantize_levels",
	"caustics_strength",
	"ripple_strength",
	"shore_foam_rings",
	"bed_refraction_strength",
	"wave_amp",
	"trail_budget",
]

# v1.6.5 F1: Zero-VRAM unified air force field & interactive pixel grass defaults
const AIR_MAX_ROTORS: int = 4
const AIR_MAX_BLASTS: int = 8
const AIR_BLAST_MAX_AGE_SEC: float = 8.0
const AIR_BLAST_MIN_ENV: float = 0.01
const DEFAULT_GRASS_ENHANCED: bool = false
const DEFAULT_GRASS_DENSITY: float = 0.65
const DEFAULT_GRASS_BLADE_HEIGHT_PX: float = 3.0
const DEFAULT_GRASS_BEND_GAIN: float = 1.0
const DEFAULT_WIND_VEC_XY: Vector2 = Vector2.ZERO
const DEFAULT_WIND_GUST_STRENGTH: float = 0.35
const DEFAULT_WIND_GUST_FREQ: float = 0.65
const DEFAULT_ANIMATE_AIR_FIELD: bool = true
const FOLIAGE_STATE_KEYS: PackedStringArray = [
	"grass_enhanced",
	"grass_density",
	"grass_blade_height_px",
	"grass_bend_gain",
	"wind_vec_xy",
	"wind_gust_strength",
	"wind_gust_freq",
]

const BIOME_PRESETS: Dictionary = {
	"temperate": {
		"c0": Vector3(0.32, 0.46, 0.24),
		"c1": Vector3(0.46, 0.42, 0.28),
		"c2": Vector3(0.30, 0.31, 0.33),
		"c3": Vector3(0.42, 0.41, 0.39),
		"water_shallow": Vector3(0.20, 0.52, 0.62),
		"water_deep": Vector3(0.07, 0.22, 0.34),
		"foam": Vector3(0.84, 0.91, 0.94),
		"strata_dark": Vector3(0.22, 0.21, 0.20),
		"water_level_z": 0.0,
	},
	"desert": {
		"c0": Vector3(0.64, 0.54, 0.38),
		"c1": Vector3(0.54, 0.43, 0.28),
		"c2": Vector3(0.34, 0.31, 0.28),
		"c3": Vector3(0.48, 0.38, 0.29),
		"water_shallow": Vector3(0.24, 0.54, 0.56),
		"water_deep": Vector3(0.08, 0.24, 0.30),
		"foam": Vector3(0.90, 0.89, 0.82),
		"strata_dark": Vector3(0.30, 0.22, 0.16),
		"water_level_z": 0.0,
	},
	"arctic": {
		"c0": Vector3(0.66, 0.72, 0.78),
		"c1": Vector3(0.46, 0.54, 0.62),
		"c2": Vector3(0.26, 0.29, 0.34),
		"c3": Vector3(0.34, 0.38, 0.44),
		"water_shallow": Vector3(0.26, 0.52, 0.68),
		"water_deep": Vector3(0.08, 0.20, 0.36),
		"foam": Vector3(0.92, 0.96, 1.00),
		"strata_dark": Vector3(0.20, 0.24, 0.30),
		"water_level_z": 0.0,
	},
	"archipelago": {
		"c0": Vector3(0.58, 0.53, 0.38),
		"c1": Vector3(0.28, 0.46, 0.26),
		"c2": Vector3(0.32, 0.32, 0.34),
		"c3": Vector3(0.42, 0.40, 0.38),
		"water_shallow": Vector3(0.18, 0.60, 0.68),
		"water_deep": Vector3(0.05, 0.24, 0.40),
		"foam": Vector3(0.90, 0.96, 0.98),
		"strata_dark": Vector3(0.24, 0.22, 0.20),
		"water_level_z": 0.0,
	},
	"urban_ruins": {
		"c0": Vector3(0.36, 0.37, 0.38),
		"c1": Vector3(0.28, 0.34, 0.25),
		"c2": Vector3(0.22, 0.23, 0.26),
		"c3": Vector3(0.46, 0.44, 0.41),
		"water_shallow": Vector3(0.22, 0.36, 0.40),
		"water_deep": Vector3(0.08, 0.14, 0.20),
		"foam": Vector3(0.76, 0.80, 0.82),
		"strata_dark": Vector3(0.16, 0.16, 0.18),
		"water_level_z": 0.0,
	},
}

@export var camera_center_vs: Vector2 = Vector2.ZERO:
	set(value):
		camera_center_vs = value
		_sync_camera_uniforms()
		_request_redraw()

@export_range(0.0, 360.0, 0.5) var camera_yaw_deg: float = 0.0:
	set(value):
		camera_yaw_deg = value if is_finite(value) else 0.0
		_sync_camera_uniforms()
		_request_redraw()

@export_range(15.0, 80.0, 0.5) var pitch_deg: float = 42.8:
	set(value):
		pitch_deg = clampf(value if is_finite(value) else 42.8, 15.0, 80.0)
		_sync_camera_uniforms()
		_request_redraw()

@export_range(1.0, 8.0, 1.0) var pixel_scale: float = 2.0:
	set(value):
		pixel_scale = clampf(value if is_finite(value) else 2.0, 1.0, 8.0)
		_sync_camera_uniforms()
		_update_draw_rect(true)

@export_range(0.5, 8.0, 0.5) var voxel_snap_xy: float = 2.0:
	set(value):
		voxel_snap_xy = clampf(value if is_finite(value) else 2.0, 0.5, 8.0)
		_sync_camera_uniforms()
		_request_redraw()

@export_range(0.5, 8.0, 0.25) var voxel_step_z: float = 1.5:
	set(value):
		voxel_step_z = clampf(value if is_finite(value) else 1.5, 0.5, 8.0)
		_sync_camera_uniforms()
		_request_redraw()

@export_range(0.0, 360.0, 1.0) var sun_az_deg: float = 315.0:
	set(value):
		sun_az_deg = value if is_finite(value) else 315.0
		_sync_lighting_uniforms()
		_request_redraw()

@export_range(5.0, 89.0, 1.0) var sun_elev_deg: float = 56.5:
	set(value):
		sun_elev_deg = clampf(value if is_finite(value) else 56.5, 5.0, 89.0)
		_sync_lighting_uniforms()
		_request_redraw()

@export_range(0.0, 1.0, 0.02) var shadow_strength: float = 0.56:
	set(value):
		shadow_strength = clampf(value if is_finite(value) else 0.56, 0.0, 1.0)
		_sync_lighting_uniforms()
		_request_redraw()

@export_range(0, 8, 1) var shading_bands: int = 5:
	set(value):
		shading_bands = clampi(value, 0, 8)
		_sync_lighting_uniforms()
		_request_redraw()

@export_range(0.0, 1.0, 0.02) var hue_shift_strength: float = 0.34:
	set(value):
		hue_shift_strength = clampf(value if is_finite(value) else 0.34, 0.0, 1.0)
		_sync_lighting_uniforms()
		_request_redraw()

@export_range(0, 32, 1) var vpl_light_steps: int = DEFAULT_VPL_LIGHT_STEPS:
	set(value):
		vpl_light_steps = clampi(value, 0, 32)
		_sync_vpl_uniforms()
		_request_redraw()

@export var animate_water: bool = true:
	set(value):
		animate_water = value
		_sync_lighting_uniforms()
		_request_redraw()

@export var unit_occlusion_enabled: bool = true
@export_range(0.0, 1.0, 0.01) var unit_occlusion_alpha: float = 0.28

@export var use_height_pyramid: bool = true:
	set(value):
		use_height_pyramid = value
		_sync_pyramid_uniforms()
		_request_redraw()

@export_group("Enhanced Water (v1.6.4)")
@export var water_enhanced: bool = DEFAULT_WATER_ENHANCED:
	set(value):
		water_enhanced = value
		_sync_water_uniforms()
		_request_redraw()

@export_range(0, 63, 1) var water_layers_mask: int = DEFAULT_WATER_LAYERS_MASK:
	set(value):
		water_layers_mask = clampi(value, 0, 63)
		_sync_water_uniforms()
		_request_redraw()

@export_range(0.0, 16.0, 1.0) var water_quantize_levels: float = DEFAULT_WATER_QUANTIZE_LEVELS:
	set(value):
		water_quantize_levels = clampf(value if is_finite(value) else DEFAULT_WATER_QUANTIZE_LEVELS, 0.0, 16.0)
		_sync_water_uniforms()
		_request_redraw()

@export_range(0.0, 1.0, 0.02) var caustics_strength: float = DEFAULT_CAUSTICS_STRENGTH:
	set(value):
		caustics_strength = clampf(value if is_finite(value) else DEFAULT_CAUSTICS_STRENGTH, 0.0, 1.0)
		_sync_water_uniforms()
		_request_redraw()

@export_range(0.0, 1.0, 0.02) var ripple_strength: float = DEFAULT_RIPPLE_STRENGTH:
	set(value):
		ripple_strength = clampf(value if is_finite(value) else DEFAULT_RIPPLE_STRENGTH, 0.0, 1.0)
		_sync_water_uniforms()
		_request_redraw()

@export_range(0.0, 6.0, 0.5) var shore_foam_rings: float = DEFAULT_SHORE_FOAM_RINGS:
	set(value):
		shore_foam_rings = clampf(value if is_finite(value) else DEFAULT_SHORE_FOAM_RINGS, 0.0, 6.0)
		_sync_water_uniforms()
		_request_redraw()

@export_range(0.0, 1.0, 0.02) var bed_refraction_strength: float = DEFAULT_BED_REFRACTION_STRENGTH:
	set(value):
		bed_refraction_strength = clampf(value if is_finite(value) else DEFAULT_BED_REFRACTION_STRENGTH, 0.0, 1.0)
		_sync_water_uniforms()
		_request_redraw()

@export_range(0.0, 3.0, 0.05) var water_wave_amp: float = DEFAULT_WATER_WAVE_AMP:
	set(value):
		water_wave_amp = clampf(value if is_finite(value) else DEFAULT_WATER_WAVE_AMP, 0.0, 3.0)
		_sync_water_uniforms()
		_request_redraw()

@export_range(20, 128, 1) var wake_trail_budget: int = DEFAULT_WAKE_TRAIL_BUDGET:
	set(value):
		wake_trail_budget = clampi(value, 20, 128)
		_sync_water_uniforms()
		_request_redraw()

@export_range(0.20, 1.0, 0.05) var wake_trail_spacing_vox: float = DEFAULT_WAKE_TRAIL_SPACING_VOX:
	set(value):
		wake_trail_spacing_vox = clampf(value if is_finite(value) else DEFAULT_WAKE_TRAIL_SPACING_VOX, 0.20, 1.0)
		_wake_dirty = true
		_request_redraw()

@export_range(1.0, 20.0, 0.5) var wake_trail_lifetime_sec: float = DEFAULT_WAKE_TRAIL_LIFETIME_SEC:
	set(value):
		wake_trail_lifetime_sec = clampf(value if is_finite(value) else DEFAULT_WAKE_TRAIL_LIFETIME_SEC, 1.0, 20.0)
		_wake_dirty = true
		_request_redraw()

@export_group("Foliage & Air Field (v1.6.5)")
@export var grass_enhanced: bool = DEFAULT_GRASS_ENHANCED:
	set(value):
		grass_enhanced = value
		_sync_air_field_uniforms()
		_request_redraw()

@export_range(0.0, 1.0, 0.02) var grass_density: float = DEFAULT_GRASS_DENSITY:
	set(value):
		grass_density = clampf(value if is_finite(value) else DEFAULT_GRASS_DENSITY, 0.0, 1.0)
		_sync_air_field_uniforms()
		_request_redraw()

@export_range(1.0, 6.0, 0.25) var grass_blade_height_px: float = DEFAULT_GRASS_BLADE_HEIGHT_PX:
	set(value):
		grass_blade_height_px = clampf(value if is_finite(value) else DEFAULT_GRASS_BLADE_HEIGHT_PX, 1.0, 6.0)
		_sync_air_field_uniforms()
		_request_redraw()

@export_range(0.0, 3.0, 0.05) var grass_bend_gain: float = DEFAULT_GRASS_BEND_GAIN:
	set(value):
		grass_bend_gain = clampf(value if is_finite(value) else DEFAULT_GRASS_BEND_GAIN, 0.0, 3.0)
		_sync_air_field_uniforms()
		_request_redraw()

@export var wind_vec_xy: Vector2 = DEFAULT_WIND_VEC_XY:
	set(value):
		var wx: float = clampf(value.x, -12.0, 12.0) if is_finite(value.x) else DEFAULT_WIND_VEC_XY.x
		var wy: float = clampf(value.y, -12.0, 12.0) if is_finite(value.y) else DEFAULT_WIND_VEC_XY.y
		wind_vec_xy = Vector2(wx, wy)
		_sync_air_field_uniforms()
		_request_redraw()

@export_range(0.0, 3.0, 0.05) var wind_gust_strength: float = DEFAULT_WIND_GUST_STRENGTH:
	set(value):
		wind_gust_strength = clampf(value if is_finite(value) else DEFAULT_WIND_GUST_STRENGTH, 0.0, 3.0)
		_sync_air_field_uniforms()
		_request_redraw()

@export_range(0.05, 4.0, 0.05) var wind_gust_freq: float = DEFAULT_WIND_GUST_FREQ:
	set(value):
		wind_gust_freq = clampf(value if is_finite(value) else DEFAULT_WIND_GUST_FREQ, 0.05, 4.0)
		_sync_air_field_uniforms()
		_request_redraw()

@export var animate_air_field: bool = DEFAULT_ANIMATE_AIR_FIELD:
	set(value):
		animate_air_field = value
		_sync_air_field_uniforms()
		_request_redraw()

@export_group("")

# Map state (CPU source of truth)
var _loaded: bool = false
var _biome: String = "temperate"
var _grid_w: int = 0
var _grid_h: int = 0
var _splat_size: int = 0
var _cell_size: float = 8.0
var _world_half_w: float = 0.0
var _world_half_d: float = 0.0
var _water_level_z: float = 0.0
var _z_min_vox: float = -32.0
var _z_max_vox: float = 64.0
var _crater_count: int = 0
var _vram_bytes: int = 0

var _heights: PackedFloat32Array = PackedFloat32Array()
var _wet_mask: PackedByteArray = PackedByteArray()
var _height_wet_buf: PackedFloat32Array = PackedFloat32Array()
var _scorch_buf: PackedByteArray = PackedByteArray()
var _base_heights: PackedFloat32Array = PackedFloat32Array()
var _base_wet_mask: PackedByteArray = PackedByteArray()
var _base_z_min_vox: float = -32.0
var _base_z_max_vox: float = 64.0
var _source_map_path: String = ""
var _biome_colors: Dictionary = {}
var _crater_log: Array[Dictionary] = []
var _point_lights: Array = []
var _point_light_pos_rad: PackedVector4Array = PackedVector4Array()
var _point_light_col_int: PackedVector4Array = PackedVector4Array()

# v1.7.0 C2: Unified Searchlights & Tactical Ground Waves (+0 B VRAM, +0 DC)
var _searchlights: Array[Dictionary] = []
var _searchlight_base_targets: Array[Vector2] = []
var _searchlight_live_targets: Array[Vector2] = []
var _searchlight_count: int = 0
var _searchlight_origin_cone: PackedVector4Array = PackedVector4Array()
var _searchlight_target_range: PackedVector4Array = PackedVector4Array()
var _searchlight_col_int: PackedVector4Array = PackedVector4Array()
var _tactical_waves: Array[Dictionary] = []
var _tactical_wave_count: int = 0
var _tactical_wave_p0_p1: PackedVector4Array = PackedVector4Array()
var _tactical_wave_params: PackedVector4Array = PackedVector4Array()
var _tactical_wave_col_int: PackedVector4Array = PackedVector4Array()
var _tactical_wave_seq: int = 0

# v1.6.0 U3: Tactical Layer state (R8 FoW + 2-bit packed treads + vector rings)
var _fow_enabled: bool = false
var _tread_enabled: bool = true
var _fow_buf: PackedByteArray = PackedByteArray()
var _tread_w: int = 0
var _tread_h: int = 0
var _tread_packed_w: int = 0
var _tread_buf: PackedByteArray = PackedByteArray()
var _fow_dirty: bool = false
var _tread_dirty: bool = false
var _tactical_dirty: bool = false
var _tactical_rings: Array = []
var _ring_pos_rad_w: PackedVector4Array = PackedVector4Array()
var _ring_col_style: PackedVector4Array = PackedVector4Array()

var _height_wet_img: Image = null
var _height_wet_tex: ImageTexture = null
var _splat_img: Image = null
var _splat_tex: ImageTexture = null
var _scorch_img: Image = null
var _scorch_tex: ImageTexture = null
var _fow_img: Image = null
var _fow_tex: ImageTexture = null
var _tread_img: Image = null
var _tread_tex: ImageTexture = null

# v1.6.0.2 P1: 2-level conservative max-height pyramid (L1=8x8, L2=32x32)
var _pyr_l1_w: int = 0
var _pyr_l1_h: int = 0
var _pyr_l2_w: int = 0
var _pyr_l2_h: int = 0
var _pyr_l1_buf: PackedFloat32Array = PackedFloat32Array()
var _pyr_l2_buf: PackedFloat32Array = PackedFloat32Array()
var _pyr_l1_img: Image = null
var _pyr_l1_tex: ImageTexture = null
var _pyr_l2_img: Image = null
var _pyr_l2_tex: ImageTexture = null

# v1.6.4 W3: Sailed-path turning wake state (lazy 128x8 FORMAT_RGBAH = 8,192 B)
var _wake_sources: Dictionary = {}
var _wake_ranked_ids: Array[String] = []
var _wake_active_count: int = 0
var _wake_active_trails_pts: int = 0
var _wake_head_xy_dir: PackedVector4Array = PackedVector4Array()
var _wake_params: PackedVector4Array = PackedVector4Array()
var _wake_meta: PackedVector4Array = PackedVector4Array()
var _wake_trail_img: Image = null
var _wake_trail_tex: ImageTexture = null
var _wake_vram_bytes: int = 0
var _wake_dirty: bool = false

# v1.6.5 F1: Zero-VRAM unified air force field state (uniform arrays only, +0 B VRAM)
var _air_time_sec: float = 0.0
var _rotor_sources: Dictionary = {}
var _rotor_ranked_ids: Array[String] = []
var _rotor_active_count: int = 0
var _rotor_pos_alt_str: PackedVector4Array = PackedVector4Array()
var _rotor_rad_ge_ph: PackedVector4Array = PackedVector4Array()
var _blast_waves: Array[Dictionary] = []
var _blast_pos_age_pow: PackedVector4Array = PackedVector4Array()
var _blast_spd_wid_dec: PackedVector4Array = PackedVector4Array()

var _shader: Shader = null
var _material: ShaderMaterial = null
var _draw_rect: Rect2 = Rect2(-640.0, -360.0, 1280.0, 720.0)
var _has_draw_rect: bool = false
var _time_sec: float = 0.0


func _init() -> void:
	z_index = -2
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	_point_light_pos_rad.resize(MAX_POINT_LIGHTS)
	_point_light_pos_rad.fill(Vector4.ZERO)
	_point_light_col_int.resize(MAX_POINT_LIGHTS)
	_point_light_col_int.fill(Vector4.ZERO)
	_searchlight_origin_cone.resize(MAX_SEARCHLIGHTS)
	_searchlight_origin_cone.fill(Vector4.ZERO)
	_searchlight_target_range.resize(MAX_SEARCHLIGHTS)
	_searchlight_target_range.fill(Vector4.ZERO)
	_searchlight_col_int.resize(MAX_SEARCHLIGHTS)
	_searchlight_col_int.fill(Vector4.ZERO)
	_tactical_wave_p0_p1.resize(MAX_TACTICAL_WAVES)
	_tactical_wave_p0_p1.fill(Vector4.ZERO)
	_tactical_wave_params.resize(MAX_TACTICAL_WAVES)
	_tactical_wave_params.fill(Vector4.ZERO)
	_tactical_wave_col_int.resize(MAX_TACTICAL_WAVES)
	_tactical_wave_col_int.fill(Vector4.ZERO)
	_ring_pos_rad_w.resize(MAX_TACTICAL_RINGS)
	_ring_pos_rad_w.fill(Vector4.ZERO)
	_ring_col_style.resize(MAX_TACTICAL_RINGS)
	_ring_col_style.fill(Vector4.ZERO)
	_wake_head_xy_dir.resize(WAKE_MAX_ACTIVE)
	_wake_head_xy_dir.fill(Vector4.ZERO)
	_wake_params.resize(WAKE_MAX_ACTIVE)
	_wake_params.fill(Vector4.ZERO)
	_wake_meta.resize(WAKE_MAX_ACTIVE)
	_wake_meta.fill(Vector4.ZERO)
	_rotor_pos_alt_str.resize(AIR_MAX_ROTORS)
	_rotor_pos_alt_str.fill(Vector4.ZERO)
	_rotor_rad_ge_ph.resize(AIR_MAX_ROTORS)
	_rotor_rad_ge_ph.fill(Vector4.ZERO)
	_blast_pos_age_pow.resize(AIR_MAX_BLASTS)
	_blast_pos_age_pow.fill(Vector4.ZERO)
	_blast_spd_wid_dec.resize(AIR_MAX_BLASTS)
	_blast_spd_wid_dec.fill(Vector4.ZERO)
	_ensure_material()


func _exit_tree() -> void:
	clear_water_wakes(true)
	clear_air_field()
	clear_tactical_waves()


func _enter_tree() -> void:
	_ensure_material()
	_sync_all_uniforms()
	_update_draw_rect(true)
	set_process(true)


func _ready() -> void:
	_ensure_material()
	_sync_all_uniforms()
	_update_draw_rect(true)


func _process(delta: float) -> void:
	if animate_water and _loaded:
		_time_sec += delta
		if _material != null:
			_material.set_shader_parameter("time_sec", _time_sec)
	if _tactical_dirty and _loaded:
		flush_tactical_textures()
	if not _wake_sources.is_empty():
		step_water_wakes(delta)
	if grass_enhanced or wind_vec_xy != Vector2.ZERO or not _rotor_sources.is_empty() or not _blast_waves.is_empty():
		step_air_field(delta)
	if not _searchlights.is_empty():
		step_searchlights(delta)
	if not _tactical_waves.is_empty():
		step_tactical_waves(delta)
	_update_draw_rect(false)


func _draw() -> void:
	if not _loaded:
		return
	if not _has_draw_rect:
		_draw_rect = _compute_visible_local_rect()
		_has_draw_rect = true
	draw_rect(_draw_rect, Color.WHITE)


func _load_terrain_shader() -> Shader:
	var candidates: Array[String] = []
	var script_obj: Script = get_script() as Script
	if script_obj != null and not script_obj.resource_path.is_empty():
		candidates.append(script_obj.resource_path.get_base_dir().path_join("voxel_terrain_canvas2d.gdshader"))
	candidates.append(SHADER_PATH)
	candidates.append("res://adapters/godot/voxel_terrain_canvas2d.gdshader")
	for cand in candidates:
		if ResourceLoader.exists(cand):
			var res: Resource = ResourceLoader.load(cand)
			if res is Shader:
				return res as Shader
		if FileAccess.file_exists(cand):
			var code: String = FileAccess.get_file_as_string(cand)
			if not code.is_empty():
				var sh := Shader.new()
				sh.code = code
				return sh
	return null


func _ensure_material() -> void:
	if _shader == null:
		_shader = _load_terrain_shader()
	if _material == null:
		_material = ShaderMaterial.new()
		if _shader != null:
			_material.shader = _shader
		material = _material
		_push_point_lights_to_material()
		_push_searchlights_to_material()
		_push_tactical_waves_to_material()
		_sync_vpl_uniforms()
		_push_rings_to_material()
		_push_wakes_to_material()
		_sync_water_uniforms()
		_sync_air_field_uniforms()
	elif material != _material:
		material = _material


func _compute_visible_local_rect() -> Rect2:
	var vp_size := Vector2(1280.0, 720.0)
	var inv_canvas := Transform2D.IDENTITY
	if is_inside_tree():
		var vp: Viewport = get_viewport()
		if vp != null:
			var vs: Vector2 = vp.get_visible_rect().size
			if vs.x > 1.0 and vs.y > 1.0:
				vp_size = vs
		inv_canvas = get_canvas_transform().affine_inverse()
	var inv_local: Transform2D = get_global_transform().affine_inverse() * inv_canvas
	var p0: Vector2 = inv_local * Vector2.ZERO
	var p1: Vector2 = inv_local * Vector2(vp_size.x, 0.0)
	var p2: Vector2 = inv_local * Vector2(0.0, vp_size.y)
	var p3: Vector2 = inv_local * vp_size
	var min_p := Vector2(
		minf(minf(p0.x, p1.x), minf(p2.x, p3.x)),
		minf(minf(p0.y, p1.y), minf(p2.y, p3.y))
	)
	var max_p := Vector2(
		maxf(maxf(p0.x, p1.x), maxf(p2.x, p3.x)),
		maxf(maxf(p0.y, p1.y), maxf(p2.y, p3.y))
	)
	var ps: float = maxf(1.0, pixel_scale)
	var margin: float = maxf(ps * 4.0, 24.0)
	min_p = ((min_p - Vector2(margin, margin)) / ps).floor() * ps
	max_p = ((max_p + Vector2(margin, margin)) / ps).ceil() * ps
	return Rect2(min_p, (max_p - min_p).max(Vector2(ps, ps)))


func _update_draw_rect(force: bool) -> void:
	var new_rect: Rect2 = _compute_visible_local_rect()
	if force or not _has_draw_rect or not new_rect.is_equal_approx(_draw_rect):
		_draw_rect = new_rect
		_has_draw_rect = true
		queue_redraw()


func _request_redraw() -> void:
	if is_inside_tree():
		_update_draw_rect(true)
	else:
		queue_redraw()


static func _arr_to_vec3(v: Variant, fallback: Vector3) -> Vector3:
	if v is Array and (v as Array).size() >= 3:
		var a: Array = v as Array
		return Vector3(float(a[0]), float(a[1]), float(a[2]))
	return fallback


func _compute_sun_dir_world() -> Vector3:
	var az_rad: float = deg_to_rad(sun_az_deg)
	var el_rad: float = deg_to_rad(sun_elev_deg)
	return Vector3(
		cos(el_rad) * cos(az_rad),
		cos(el_rad) * sin(az_rad),
		sin(el_rad)
	)


func _sync_camera_uniforms() -> void:
	if _material == null:
		return
	_material.set_shader_parameter("cam_center_xy", camera_center_vs)
	_material.set_shader_parameter("cam_yaw_rad", deg_to_rad(camera_yaw_deg))
	_material.set_shader_parameter("pitch_rad", deg_to_rad(clampf(pitch_deg, 15.0, 80.0)))
	_material.set_shader_parameter("pixel_scale", maxf(1.0, pixel_scale))
	_material.set_shader_parameter("voxel_snap_xy", voxel_snap_xy)
	_material.set_shader_parameter("voxel_step_z", voxel_step_z)


func _push_point_lights_to_material() -> void:
	if _material == null:
		return
	if _point_light_pos_rad.size() != MAX_POINT_LIGHTS:
		_point_light_pos_rad.resize(MAX_POINT_LIGHTS)
		_point_light_pos_rad.fill(Vector4.ZERO)
	if _point_light_col_int.size() != MAX_POINT_LIGHTS:
		_point_light_col_int.resize(MAX_POINT_LIGHTS)
		_point_light_col_int.fill(Vector4.ZERO)
	_material.set_shader_parameter("u_point_light_count", mini(_point_lights.size(), MAX_POINT_LIGHTS))
	_material.set_shader_parameter("u_point_light_pos_rad", _point_light_pos_rad)
	_material.set_shader_parameter("u_point_light_col_int", _point_light_col_int)


func _rebuild_point_light_packed() -> void:
	_point_light_pos_rad.resize(MAX_POINT_LIGHTS)
	_point_light_col_int.resize(MAX_POINT_LIGHTS)
	var cnt: int = mini(_point_lights.size(), MAX_POINT_LIGHTS)
	for i in range(MAX_POINT_LIGHTS):
		if i < cnt:
			var entry: Dictionary = _point_lights[i]
			var p: Array = entry["pos_vs"]
			var c: Array = entry["color"]
			_point_light_pos_rad[i] = Vector4(float(p[0]), float(p[1]), float(p[2]), float(entry["radius_vox"]))
			_point_light_col_int[i] = Vector4(float(c[0]), float(c[1]), float(c[2]), float(entry["intensity"]))
		else:
			_point_light_pos_rad[i] = Vector4.ZERO
			_point_light_col_int[i] = Vector4.ZERO


static func _validate_point_light_entry(raw: Variant, strict_json: bool = false) -> Dictionary:
	if typeof(raw) != TYPE_DICTIONARY:
		return {"ok": false, "error": "entry must be a dictionary"}
	var d: Dictionary = raw as Dictionary
	var pos_v: Variant = d.get("pos_vs", null)
	var px: float = 0.0
	var py: float = 0.0
	var pz: float = 0.0
	if not strict_json and pos_v is Vector3:
		var pv: Vector3 = pos_v as Vector3
		if not (is_finite(pv.x) and is_finite(pv.y) and is_finite(pv.z)):
			return {"ok": false, "error": "pos_vs entries must be finite numbers"}
		px = pv.x
		py = pv.y
		pz = pv.z
	elif typeof(pos_v) == TYPE_ARRAY and (pos_v as Array).size() == 3:
		var pa: Array = pos_v as Array
		if not _is_finite_num(pa[0]) or not _is_finite_num(pa[1]) or not _is_finite_num(pa[2]):
			return {"ok": false, "error": "pos_vs entries must be finite numbers"}
		px = float(pa[0])
		py = float(pa[1])
		pz = float(pa[2])
	else:
		return {"ok": false, "error": "pos_vs must be a 3-element numeric array" if strict_json else "pos_vs must be a Vector3 or 3-element numeric array"}
	if absf(px) > MAX_WORLD_COORD or absf(py) > MAX_WORLD_COORD:
		return {"ok": false, "error": "pos_vs xy out of bounds [-8192..8192]"}
	if absf(pz) > MAX_Z_COORD:
		return {"ok": false, "error": "pos_vs z out of bounds [-512..512]"}

	var rad_v: Variant = d.get("radius_vox", null)
	if not _is_finite_num(rad_v):
		return {"ok": false, "error": "radius_vox must be a finite number"}
	var rad: float = float(rad_v)
	if rad <= 0.0 or rad > MAX_POINT_LIGHT_RADIUS_VOX:
		return {"ok": false, "error": "radius_vox out of range (0.0..512.0]"}

	var col_v: Variant = d.get("color", null)
	var cr: float = 1.0
	var cg: float = 1.0
	var cb: float = 1.0
	if not strict_json and col_v is Color:
		var cv: Color = col_v as Color
		if not (is_finite(cv.r) and is_finite(cv.g) and is_finite(cv.b)):
			return {"ok": false, "error": "color entries must be finite numbers"}
		cr = cv.r
		cg = cv.g
		cb = cv.b
	elif typeof(col_v) == TYPE_ARRAY and (col_v as Array).size() == 3:
		var ca: Array = col_v as Array
		if not _is_finite_num(ca[0]) or not _is_finite_num(ca[1]) or not _is_finite_num(ca[2]):
			return {"ok": false, "error": "color entries must be finite numbers"}
		cr = float(ca[0])
		cg = float(ca[1])
		cb = float(ca[2])
	elif not strict_json and not d.has("color"):
		cr = 1.0
		cg = 1.0
		cb = 1.0
	else:
		return {"ok": false, "error": "color must be a 3-element numeric array" if strict_json else "color must be a Color or 3-element numeric array"}
	if cr < 0.0 or cr > 1.0 or cg < 0.0 or cg > 1.0 or cb < 0.0 or cb > 1.0:
		return {"ok": false, "error": "color components out of range [0.0..1.0]"}

	var inten: float = 1.0
	if d.has("intensity"):
		var int_v: Variant = d["intensity"]
		if not _is_finite_num(int_v):
			return {"ok": false, "error": "intensity must be a finite number"}
		inten = float(int_v)
		if inten < 0.0 or inten > MAX_POINT_LIGHT_INTENSITY:
			return {"ok": false, "error": "intensity out of range [0.0..4.0]"}

	return {
		"ok": true,
		"dict": {
			"pos_vs": [px, py, pz],
			"radius_vox": rad,
			"color": [cr, cg, cb],
			"intensity": inten,
		},
	}


## Set up to 16 unified dynamic point lights shared between terrain and units.
func set_point_lights(lights: Array) -> void:
	var canonical: Array = []
	for raw in lights:
		if canonical.size() >= MAX_POINT_LIGHTS:
			break
		var check: Dictionary = _validate_point_light_entry(raw, false)
		if bool(check["ok"]):
			canonical.append(check["dict"])
	_point_lights = canonical
	_rebuild_point_light_packed()
	_push_point_lights_to_material()
	_request_redraw()


func clear_point_lights() -> void:
	_point_lights.clear()
	_rebuild_point_light_packed()
	_push_point_lights_to_material()
	_request_redraw()


func get_point_lights_packed() -> Dictionary:
	return {
		"count": _point_lights.size(),
		"pos_rad": _point_light_pos_rad.duplicate(),
		"col_int": _point_light_col_int.duplicate(),
	}


func sync_point_lights_to_batch(batch_or_units: Variant) -> void:
	if batch_or_units == null:
		return
	var packed: Dictionary = get_point_lights_packed()
	var cnt: int = int(packed["count"])
	var pr: PackedVector4Array = packed["pos_rad"]
	var ci: PackedVector4Array = packed["col_int"]
	if batch_or_units is Object and is_instance_valid(batch_or_units) and (batch_or_units as Object).has_method("set_unified_point_lights"):
		(batch_or_units as Object).call("set_unified_point_lights", cnt, pr, ci)
	elif batch_or_units is Array:
		for item in (batch_or_units as Array):
			if item is Object and is_instance_valid(item) and (item as Object).has_method("set_unified_point_lights"):
				(item as Object).call("set_unified_point_lights", cnt, pr, ci)


func _sync_lighting_uniforms() -> void:
	if _material == null:
		return
	_material.set_shader_parameter("sun_dir_world", _compute_sun_dir_world())
	_material.set_shader_parameter("shadow_strength", shadow_strength)
	_material.set_shader_parameter("shading_bands", shading_bands)
	_material.set_shader_parameter("hue_shift_strength", hue_shift_strength)
	_material.set_shader_parameter("animate_water", animate_water)
	_material.set_shader_parameter("time_sec", _time_sec)
	_push_point_lights_to_material()
	_push_searchlights_to_material()
	_sync_vpl_uniforms()


func _sync_vpl_uniforms() -> void:
	if _material == null:
		return
	_material.set_shader_parameter("vpl_light_steps", clampi(vpl_light_steps, 0, 32))


# ---- v1.7.0 C2: Unified Searchlights (STATIC / SWEEP / CIRCLE / FOLLOW) ----

func _push_searchlights_to_material() -> void:
	if _material == null:
		return
	if _searchlight_origin_cone.size() != MAX_SEARCHLIGHTS:
		_searchlight_origin_cone.resize(MAX_SEARCHLIGHTS)
		_searchlight_origin_cone.fill(Vector4.ZERO)
	if _searchlight_target_range.size() != MAX_SEARCHLIGHTS:
		_searchlight_target_range.resize(MAX_SEARCHLIGHTS)
		_searchlight_target_range.fill(Vector4.ZERO)
	if _searchlight_col_int.size() != MAX_SEARCHLIGHTS:
		_searchlight_col_int.resize(MAX_SEARCHLIGHTS)
		_searchlight_col_int.fill(Vector4.ZERO)
	_material.set_shader_parameter("u_searchlight_count", mini(_searchlight_count, MAX_SEARCHLIGHTS))
	_material.set_shader_parameter("u_searchlight_origin_cone", _searchlight_origin_cone)
	_material.set_shader_parameter("u_searchlight_target_range", _searchlight_target_range)
	_material.set_shader_parameter("u_searchlight_col_int", _searchlight_col_int)


func _rebuild_searchlight_packed() -> void:
	_searchlight_origin_cone.resize(MAX_SEARCHLIGHTS)
	_searchlight_target_range.resize(MAX_SEARCHLIGHTS)
	_searchlight_col_int.resize(MAX_SEARCHLIGHTS)
	var cnt: int = mini(_searchlights.size(), MAX_SEARCHLIGHTS)
	_searchlight_count = cnt
	for i in range(MAX_SEARCHLIGHTS):
		if i < cnt:
			var entry: Dictionary = _searchlights[i]
			var orig: Array = entry["origin_vox"]
			var live: Vector2 = _searchlight_live_targets[i] if i < _searchlight_live_targets.size() else Vector2(float(entry["target_xy"][0]), float(entry["target_xy"][1]))
			var col: Array = entry["color"]
			_searchlight_origin_cone[i] = Vector4(float(orig[0]), float(orig[1]), float(orig[2]), float(entry["cone_rad"]))
			_searchlight_target_range[i] = Vector4(live.x, live.y, float(entry["range_vox"]), float(entry["behavior_mode"]))
			_searchlight_col_int[i] = Vector4(float(col[0]), float(col[1]), float(col[2]), float(entry["intensity"]))
		else:
			_searchlight_origin_cone[i] = Vector4.ZERO
			_searchlight_target_range[i] = Vector4.ZERO
			_searchlight_col_int[i] = Vector4.ZERO


static func _validate_searchlight_entry(raw: Variant, idx: int, strict_json: bool = false) -> Dictionary:
	if typeof(raw) != TYPE_DICTIONARY:
		return {"ok": false, "error": "searchlight entry must be a dictionary"}
	var d: Dictionary = raw as Dictionary
	var lid: String = "sl_%d" % idx
	if d.has("id"):
		var id_v: Variant = d["id"]
		if typeof(id_v) != TYPE_STRING or not _is_safe_unit_name(id_v as String):
			return {"ok": false, "error": "id must match ^[A-Za-z0-9_-]{1,64}$"}
		lid = id_v as String
	elif strict_json:
		return {"ok": false, "error": "id is required"}

	var orig_v: Variant = d.get("origin_vox", null)
	var ox: float = 0.0
	var oy: float = 0.0
	var oz: float = 24.0
	if not strict_json and orig_v is Vector3:
		var ov: Vector3 = orig_v as Vector3
		if not (is_finite(ov.x) and is_finite(ov.y) and is_finite(ov.z)):
			return {"ok": false, "error": "origin_vox entries must be finite numbers"}
		ox = ov.x
		oy = ov.y
		oz = ov.z
	elif typeof(orig_v) == TYPE_ARRAY and (orig_v as Array).size() == 3:
		var oa: Array = orig_v as Array
		if not _is_finite_num(oa[0]) or not _is_finite_num(oa[1]) or not _is_finite_num(oa[2]):
			return {"ok": false, "error": "origin_vox entries must be finite numbers"}
		ox = float(oa[0])
		oy = float(oa[1])
		oz = float(oa[2])
	else:
		return {"ok": false, "error": "origin_vox must be a 3-element numeric array" if strict_json else "origin_vox must be a Vector3 or 3-element numeric array"}
	if absf(ox) > MAX_WORLD_COORD or absf(oy) > MAX_WORLD_COORD:
		return {"ok": false, "error": "origin_vox xy out of bounds [-8192..8192]"}
	if absf(oz) > MAX_Z_COORD:
		return {"ok": false, "error": "origin_vox z out of bounds [-512..512]"}

	var tgt_v: Variant = d.get("target_xy", null)
	var tx: float = ox + 64.0
	var ty: float = oy
	if not strict_json and tgt_v is Vector2:
		var tv: Vector2 = tgt_v as Vector2
		if not (is_finite(tv.x) and is_finite(tv.y)):
			return {"ok": false, "error": "target_xy entries must be finite numbers"}
		tx = tv.x
		ty = tv.y
	elif typeof(tgt_v) == TYPE_ARRAY and (tgt_v as Array).size() == 2:
		var ta: Array = tgt_v as Array
		if not _is_finite_num(ta[0]) or not _is_finite_num(ta[1]):
			return {"ok": false, "error": "target_xy entries must be finite numbers"}
		tx = float(ta[0])
		ty = float(ta[1])
	else:
		return {"ok": false, "error": "target_xy must be a 2-element numeric array" if strict_json else "target_xy must be a Vector2 or 2-element numeric array"}
	if absf(tx) > MAX_WORLD_COORD or absf(ty) > MAX_WORLD_COORD:
		return {"ok": false, "error": "target_xy out of bounds [-8192..8192]"}

	var cone_rad: float = 0.35
	if d.has("cone_rad"):
		if not _is_finite_num(d["cone_rad"]):
			return {"ok": false, "error": "cone_rad must be a finite number"}
		cone_rad = float(d["cone_rad"])
		if cone_rad < 0.02 or cone_rad > 1.35:
			return {"ok": false, "error": "cone_rad out of range [0.02..1.35]"}

	var range_vox: float = 160.0
	if d.has("range_vox"):
		if not _is_finite_num(d["range_vox"]):
			return {"ok": false, "error": "range_vox must be a finite number"}
		range_vox = float(d["range_vox"])
		if range_vox <= 0.0 or range_vox > MAX_SEARCHLIGHT_RANGE_VOX:
			return {"ok": false, "error": "range_vox out of range (0.0..512.0]"}

	var col_v: Variant = d.get("color", null)
	var cr: float = 1.0
	var cg: float = 0.96
	var cb: float = 0.78
	if not strict_json and col_v is Color:
		var cv: Color = col_v as Color
		if not (is_finite(cv.r) and is_finite(cv.g) and is_finite(cv.b)):
			return {"ok": false, "error": "color entries must be finite numbers"}
		cr = cv.r
		cg = cv.g
		cb = cv.b
	elif typeof(col_v) == TYPE_ARRAY and (col_v as Array).size() == 3:
		var ca: Array = col_v as Array
		if not _is_finite_num(ca[0]) or not _is_finite_num(ca[1]) or not _is_finite_num(ca[2]):
			return {"ok": false, "error": "color entries must be finite numbers"}
		cr = float(ca[0])
		cg = float(ca[1])
		cb = float(ca[2])
	elif d.has("color"):
		return {"ok": false, "error": "color must be a 3-element numeric array" if strict_json else "color must be a Color or 3-element numeric array"}
	if cr < 0.0 or cr > 1.0 or cg < 0.0 or cg > 1.0 or cb < 0.0 or cb > 1.0:
		return {"ok": false, "error": "color components out of range [0.0..1.0]"}

	var inten: float = 1.25
	if d.has("intensity"):
		if not _is_finite_num(d["intensity"]):
			return {"ok": false, "error": "intensity must be a finite number"}
		inten = float(d["intensity"])
		if inten < 0.0 or inten > MAX_SEARCHLIGHT_INTENSITY:
			return {"ok": false, "error": "intensity out of range [0.0..4.0]"}

	var bmode: int = SEARCHLIGHT_STATIC
	if d.has("behavior_mode"):
		if not _is_finite_num(d["behavior_mode"]):
			return {"ok": false, "error": "behavior_mode must be an integer in [0..3]"}
		var bf: float = float(d["behavior_mode"])
		if floor(bf) != bf or bf < 0.0 or bf > 3.0:
			return {"ok": false, "error": "behavior_mode must be an integer in [0..3]"}
		bmode = int(bf)

	var sweep_amp: float = 0.45
	if d.has("sweep_amp_rad"):
		if not _is_finite_num(d["sweep_amp_rad"]):
			return {"ok": false, "error": "sweep_amp_rad must be a finite number"}
		sweep_amp = float(d["sweep_amp_rad"])
		if sweep_amp < 0.0 or sweep_amp > PI:
			return {"ok": false, "error": "sweep_amp_rad out of range [0.0..PI]"}

	var sweep_spd: float = 1.1
	if d.has("sweep_speed"):
		if not _is_finite_num(d["sweep_speed"]):
			return {"ok": false, "error": "sweep_speed must be a finite number"}
		sweep_spd = float(d["sweep_speed"])
		if sweep_spd < -16.0 or sweep_spd > 16.0:
			return {"ok": false, "error": "sweep_speed out of range [-16.0..16.0]"}

	var orbit_r: float = 0.0
	if d.has("orbit_radius_vox"):
		if not _is_finite_num(d["orbit_radius_vox"]):
			return {"ok": false, "error": "orbit_radius_vox must be a finite number"}
		orbit_r = float(d["orbit_radius_vox"])
		if orbit_r < 0.0 or orbit_r > MAX_SEARCHLIGHT_ORBIT_VOX:
			return {"ok": false, "error": "orbit_radius_vox out of range [0.0..512.0]"}

	var phase: float = 0.0
	if d.has("phase"):
		if not _is_finite_num(d["phase"]):
			return {"ok": false, "error": "phase must be a finite number"}
		phase = float(d["phase"])
		if phase < -64.0 or phase > 64.0:
			return {"ok": false, "error": "phase out of range [-64.0..64.0]"}

	return {
		"ok": true,
		"dict": {
			"id": lid,
			"origin_vox": [ox, oy, oz],
			"target_xy": [tx, ty],
			"cone_rad": cone_rad,
			"range_vox": range_vox,
			"color": [cr, cg, cb],
			"intensity": inten,
			"behavior_mode": bmode,
			"sweep_amp_rad": sweep_amp,
			"sweep_speed": sweep_spd,
			"orbit_radius_vox": orbit_r,
			"phase": phase,
		},
	}


## Set up to 4 unified searchlights shared between terrain, units, and swarms.
func set_searchlights(lights: Array) -> void:
	var canonical: Array[Dictionary] = []
	var base_tgts: Array[Vector2] = []
	var live_tgts: Array[Vector2] = []
	for i in range(lights.size()):
		if canonical.size() >= MAX_SEARCHLIGHTS:
			break
		var check: Dictionary = _validate_searchlight_entry(lights[i], canonical.size(), false)
		if bool(check["ok"]):
			var entry: Dictionary = check["dict"] as Dictionary
			var ta: Array = entry["target_xy"] as Array
			var tv := Vector2(float(ta[0]), float(ta[1]))
			canonical.append(entry)
			base_tgts.append(tv)
			live_tgts.append(tv)
	_searchlights = canonical
	_searchlight_base_targets = base_tgts
	_searchlight_live_targets = live_tgts
	_rebuild_searchlight_packed()
	_push_searchlights_to_material()
	_request_redraw()


func clear_searchlights() -> void:
	_searchlights.clear()
	_searchlight_base_targets.clear()
	_searchlight_live_targets.clear()
	_rebuild_searchlight_packed()
	_push_searchlights_to_material()
	_request_redraw()


func get_searchlights() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for entry in _searchlights:
		out.append(entry.duplicate(true))
	return out


func set_searchlight_follow_target(id: String, target_xy: Vector2) -> bool:
	if id.is_empty() or not is_finite(target_xy.x) or not is_finite(target_xy.y):
		return false
	if absf(target_xy.x) > MAX_WORLD_COORD or absf(target_xy.y) > MAX_WORLD_COORD:
		return false
	for i in range(_searchlights.size()):
		if str(_searchlights[i]["id"]) == id:
			_searchlights[i]["target_xy"] = [target_xy.x, target_xy.y]
			_searchlight_base_targets[i] = target_xy
			_searchlight_live_targets[i] = target_xy
			_rebuild_searchlight_packed()
			_push_searchlights_to_material()
			_request_redraw()
			return true
	return false


func step_searchlights(dt: float) -> void:
	if _searchlights.is_empty() or not is_finite(dt) or dt <= 0.0:
		return
	var safe_dt: float = clampf(dt, 0.0, 0.25)
	var moved: bool = false
	for i in range(_searchlights.size()):
		var entry: Dictionary = _searchlights[i]
		var bmode: int = int(entry["behavior_mode"])
		if bmode != SEARCHLIGHT_SWEEP and bmode != SEARCHLIGHT_CIRCLE:
			continue
		var spd: float = float(entry["sweep_speed"])
		var ph: float = float(entry["phase"]) + spd * safe_dt
		if absf(ph) > TAU * 4.0:
			ph = fmod(ph, TAU)
		entry["phase"] = ph
		var orig_a: Array = entry["origin_vox"] as Array
		var orig_xy := Vector2(float(orig_a[0]), float(orig_a[1]))
		var base_t: Vector2 = _searchlight_base_targets[i]
		if bmode == SEARCHLIGHT_SWEEP:
			var rel: Vector2 = base_t - orig_xy
			var rlen: float = rel.length()
			if rlen > 1e-4:
				var ang: float = rel.angle() + sin(ph) * float(entry["sweep_amp_rad"])
				_searchlight_live_targets[i] = orig_xy + Vector2(cos(ang), sin(ang)) * rlen
				moved = true
		elif bmode == SEARCHLIGHT_CIRCLE:
			var orbit_r: float = float(entry["orbit_radius_vox"])
			if orbit_r <= 0.001:
				orbit_r = maxf(16.0, base_t.distance_to(orig_xy) * 0.45)
			_searchlight_live_targets[i] = base_t + Vector2(cos(ph), sin(ph)) * orbit_r
			moved = true
	if moved:
		_rebuild_searchlight_packed()
		_push_searchlights_to_material()
		queue_redraw()


func get_searchlights_packed() -> Dictionary:
	return {
		"count": mini(_searchlight_count, MAX_SEARCHLIGHTS),
		"origin_cone": _searchlight_origin_cone.duplicate(),
		"target_range": _searchlight_target_range.duplicate(),
		"col_int": _searchlight_col_int.duplicate(),
	}


func sync_searchlights_to_batch(batch_or_units: Variant) -> void:
	if batch_or_units == null:
		return
	var packed: Dictionary = get_searchlights_packed()
	var cnt: int = int(packed["count"])
	var oc: PackedVector4Array = packed["origin_cone"]
	var tr: PackedVector4Array = packed["target_range"]
	var ci: PackedVector4Array = packed["col_int"]
	if batch_or_units is Object and is_instance_valid(batch_or_units) and (batch_or_units as Object).has_method("set_searchlights"):
		(batch_or_units as Object).call("set_searchlights", cnt, oc, tr, ci)
	elif batch_or_units is Array:
		for item in (batch_or_units as Array):
			if item is Object and is_instance_valid(item) and (item as Object).has_method("set_searchlights"):
				(item as Object).call("set_searchlights", cnt, oc, tr, ci)


## Exact CPU mirror of GPU 2D searchlight cone + range + pool hot-spot reveal test.
func query_searchlight_reveal(world_xy: Vector2, respect_fow: bool = false) -> Dictionary:
	var light_ids: Array[String] = []
	if not is_finite(world_xy.x) or not is_finite(world_xy.y):
		return {"revealed": false, "strength": 0.0, "light_ids": light_ids}
	if respect_fow and _fow_enabled and get_fow_state(world_xy) < 2:
		return {"revealed": false, "strength": 0.0, "light_ids": light_ids}
	var total_strength: float = 0.0
	var cnt: int = mini(_searchlights.size(), MAX_SEARCHLIGHTS)
	for i in range(cnt):
		var entry: Dictionary = _searchlights[i]
		var inten: float = float(entry["intensity"])
		if inten <= 0.001:
			continue
		var orig_a: Array = entry["origin_vox"] as Array
		var orig_xy := Vector2(float(orig_a[0]), float(orig_a[1]))
		var cone_rad: float = clampf(float(entry["cone_rad"]), 0.02, 1.35)
		var range_vox: float = maxf(1.0, float(entry["range_vox"]))
		var live_t: Vector2 = _searchlight_live_targets[i] if i < _searchlight_live_targets.size() else Vector2(float(entry["target_xy"][0]), float(entry["target_xy"][1]))
		var to_tgt: Vector2 = live_t - orig_xy
		var t_len: float = to_tgt.length()
		if t_len <= 1e-4:
			continue
		var dir_2d: Vector2 = to_tgt / t_len
		var rel_xy: Vector2 = world_xy - orig_xy
		var dist_xy: float = rel_xy.length()
		if dist_xy > range_vox:
			continue
		var cone_w: float = 1.0
		if dist_xy > 1e-4:
			var ang_cos: float = (rel_xy / dist_xy).dot(dir_2d)
			var cos_outer: float = cos(cone_rad)
			var cos_inner: float = cos(cone_rad * 0.72)
			cone_w = smoothstep(cos_outer, cos_inner, ang_cos)
		var r_t: float = 1.0 - (dist_xy / range_vox)
		var beam_att: float = cone_w * r_t * (0.45 + 0.55 * r_t)
		var pool_d_along: float = minf(t_len, range_vox)
		var pool_center: Vector2 = orig_xy + dir_2d * pool_d_along
		var pool_r: float = maxf(4.0, pool_d_along * tan(cone_rad))
		var pool_dist: float = world_xy.distance_to(pool_center)
		var pool_w: float = smoothstep(pool_r, pool_r * 0.25, pool_dist)
		var beam_or_pool: float = maxf(beam_att, pool_w * 0.85)
		if beam_or_pool > 0.0001:
			light_ids.append(str(entry["id"]))
			total_strength += beam_or_pool * inten
	var revealed: bool = not light_ids.is_empty()
	return {
		"revealed": revealed,
		"strength": clampf(total_strength, 0.0, 4.0) if revealed else 0.0,
		"light_ids": light_ids,
	}


# ---- v1.7.0 C2: FoW-Safe Tactical Ground Waves (SONIC_REFRACT & LASER_BEAM) ----

func _push_tactical_waves_to_material() -> void:
	if _material == null:
		return
	if _tactical_wave_p0_p1.size() != MAX_TACTICAL_WAVES:
		_tactical_wave_p0_p1.resize(MAX_TACTICAL_WAVES)
		_tactical_wave_p0_p1.fill(Vector4.ZERO)
	if _tactical_wave_params.size() != MAX_TACTICAL_WAVES:
		_tactical_wave_params.resize(MAX_TACTICAL_WAVES)
		_tactical_wave_params.fill(Vector4.ZERO)
	if _tactical_wave_col_int.size() != MAX_TACTICAL_WAVES:
		_tactical_wave_col_int.resize(MAX_TACTICAL_WAVES)
		_tactical_wave_col_int.fill(Vector4.ZERO)
	_material.set_shader_parameter("u_tactical_wave_count", mini(_tactical_wave_count, MAX_TACTICAL_WAVES))
	_material.set_shader_parameter("u_tactical_wave_p0_p1", _tactical_wave_p0_p1)
	_material.set_shader_parameter("u_tactical_wave_params", _tactical_wave_params)
	_material.set_shader_parameter("u_tactical_wave_col_int", _tactical_wave_col_int)


func _rebuild_tactical_waves_packed() -> void:
	_tactical_wave_p0_p1.resize(MAX_TACTICAL_WAVES)
	_tactical_wave_params.resize(MAX_TACTICAL_WAVES)
	_tactical_wave_col_int.resize(MAX_TACTICAL_WAVES)
	var cnt: int = mini(_tactical_waves.size(), MAX_TACTICAL_WAVES)
	_tactical_wave_count = cnt
	for i in range(MAX_TACTICAL_WAVES):
		if i < cnt:
			var w: Dictionary = _tactical_waves[i]
			var kind: int = int(w["kind"])
			var col: Color = w["color"]
			if kind == TACTICAL_WAVE_SONIC:
				var orig: Vector2 = w["origin_xy"]
				var dir: Vector2 = w["dir_xy"]
				var dist: float = float(w["dist_vox"])
				var max_r: float = maxf(1.0, float(w["max_range_vox"]))
				var fade: float = clampf((max_r - dist) / maxf(1.0, max_r * 0.25), 0.0, 1.0)
				_tactical_wave_p0_p1[i] = Vector4(orig.x, orig.y, dir.x, dir.y)
				_tactical_wave_params[i] = Vector4(float(TACTICAL_WAVE_SONIC), dist, float(w["half_width_vox"]), float(w["refract_amp_vox"]) * fade)
				_tactical_wave_col_int[i] = Vector4(col.r, col.g, col.b, clampf(col.a, 0.0, 1.0) * fade)
			else:
				var p0: Vector2 = w["p0_xy"]
				var p1: Vector2 = w["p1_xy"]
				var dur: float = maxf(0.01, float(w["duration_s"]))
				var fade: float = clampf(1.0 - float(w["age_s"]) / dur, 0.0, 1.0)
				_tactical_wave_p0_p1[i] = Vector4(p0.x, p0.y, p1.x, p1.y)
				_tactical_wave_params[i] = Vector4(float(TACTICAL_WAVE_LASER), float(w["core_w"]), float(w["halo_w"]), fade)
				_tactical_wave_col_int[i] = Vector4(col.r, col.g, col.b, clampf(col.a, 0.0, 1.0))
		else:
			_tactical_wave_p0_p1[i] = Vector4.ZERO
			_tactical_wave_params[i] = Vector4.ZERO
			_tactical_wave_col_int[i] = Vector4.ZERO


func trigger_sonic_wave(
	origin_xy: Vector2,
	dir_xy: Vector2,
	speed_vox_s: float = 140.0,
	max_range_vox: float = 180.0,
	half_width_vox: float = 14.0,
	refract_amp_vox: float = 5.0,
	color: Color = Color(0.55, 0.92, 1.0)
) -> String:
	if (
		not is_finite(origin_xy.x)
		or not is_finite(origin_xy.y)
		or not is_finite(dir_xy.x)
		or not is_finite(dir_xy.y)
		or not is_finite(speed_vox_s)
		or not is_finite(max_range_vox)
		or not is_finite(half_width_vox)
		or not is_finite(refract_amp_vox)
	):
		return ""
	if speed_vox_s <= 0.0 or max_range_vox <= 0.0 or dir_xy.length_squared() <= 1e-8:
		return ""
	if _tactical_waves.size() >= MAX_TACTICAL_WAVES:
		_tactical_waves.pop_front()
	_tactical_wave_seq += 1
	var wid: String = "wave_sonic_%d" % _tactical_wave_seq
	_tactical_waves.append({
		"id": wid,
		"kind": TACTICAL_WAVE_SONIC,
		"origin_xy": origin_xy,
		"dir_xy": dir_xy.normalized(),
		"dist_vox": 0.0,
		"speed_vox_s": speed_vox_s,
		"max_range_vox": max_range_vox,
		"half_width_vox": maxf(2.0, half_width_vox),
		"refract_amp_vox": maxf(0.0, refract_amp_vox),
		"color": color,
	})
	_rebuild_tactical_waves_packed()
	_push_tactical_waves_to_material()
	_request_redraw()
	return wid


func trigger_laser_beam(
	p0_xy: Vector2,
	p1_xy: Vector2,
	duration_s: float = 0.35,
	core_w: float = 1.8,
	halo_w: float = 5.5,
	color: Color = Color(1.0, 0.22, 0.18)
) -> String:
	if (
		not is_finite(p0_xy.x)
		or not is_finite(p0_xy.y)
		or not is_finite(p1_xy.x)
		or not is_finite(p1_xy.y)
		or not is_finite(duration_s)
		or not is_finite(core_w)
		or not is_finite(halo_w)
	):
		return ""
	if duration_s <= 0.0 or core_w <= 0.0:
		return ""
	if _tactical_waves.size() >= MAX_TACTICAL_WAVES:
		_tactical_waves.pop_front()
	_tactical_wave_seq += 1
	var wid: String = "wave_laser_%d" % _tactical_wave_seq
	_tactical_waves.append({
		"id": wid,
		"kind": TACTICAL_WAVE_LASER,
		"p0_xy": p0_xy,
		"p1_xy": p1_xy,
		"age_s": 0.0,
		"duration_s": duration_s,
		"core_w": maxf(0.25, core_w),
		"halo_w": maxf(maxf(0.25, core_w) + 0.5, halo_w),
		"color": color,
	})
	_rebuild_tactical_waves_packed()
	_push_tactical_waves_to_material()
	_request_redraw()
	return wid


func step_tactical_waves(dt: float) -> void:
	if _tactical_waves.is_empty() or not is_finite(dt) or dt <= 0.0:
		return
	var safe_dt: float = clampf(dt, 0.0, 0.25)
	var kept: Array[Dictionary] = []
	for w in _tactical_waves:
		var kind: int = int(w["kind"])
		if kind == TACTICAL_WAVE_SONIC:
			var nd: float = float(w["dist_vox"]) + float(w["speed_vox_s"]) * safe_dt
			if nd < float(w["max_range_vox"]):
				w["dist_vox"] = nd
				kept.append(w)
		else:
			var na: float = float(w["age_s"]) + safe_dt
			if na < float(w["duration_s"]):
				w["age_s"] = na
				kept.append(w)
	_tactical_waves = kept
	_rebuild_tactical_waves_packed()
	_push_tactical_waves_to_material()
	queue_redraw()


func clear_tactical_waves() -> void:
	_tactical_waves.clear()
	_rebuild_tactical_waves_packed()
	_push_tactical_waves_to_material()
	_request_redraw()


func get_active_tactical_waves() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for w in _tactical_waves:
		out.append(w.duplicate(true))
	return out


func _sync_water_uniforms() -> void:
	if _material == null:
		return
	_material.set_shader_parameter("water_enhanced", water_enhanced)
	_material.set_shader_parameter("water_layers_mask", clampi(water_layers_mask, 0, 63))
	_material.set_shader_parameter("water_quantize_levels", clampf(water_quantize_levels, 0.0, 16.0))
	_material.set_shader_parameter("caustics_strength", clampf(caustics_strength, 0.0, 1.0))
	_material.set_shader_parameter("ripple_strength", clampf(ripple_strength, 0.0, 1.0))
	_material.set_shader_parameter("shore_foam_rings", clampf(shore_foam_rings, 0.0, 6.0))
	_material.set_shader_parameter("bed_refraction_strength", clampf(bed_refraction_strength, 0.0, 1.0))
	_material.set_shader_parameter("water_wave_amp", clampf(water_wave_amp, 0.0, 3.0))


func _reset_water_defaults() -> void:
	water_enhanced = DEFAULT_WATER_ENHANCED
	water_layers_mask = DEFAULT_WATER_LAYERS_MASK
	water_quantize_levels = DEFAULT_WATER_QUANTIZE_LEVELS
	caustics_strength = DEFAULT_CAUSTICS_STRENGTH
	ripple_strength = DEFAULT_RIPPLE_STRENGTH
	shore_foam_rings = DEFAULT_SHORE_FOAM_RINGS
	bed_refraction_strength = DEFAULT_BED_REFRACTION_STRENGTH
	water_wave_amp = DEFAULT_WATER_WAVE_AMP
	wake_trail_budget = DEFAULT_WAKE_TRAIL_BUDGET


func _is_water_default() -> bool:
	return (
		water_enhanced == DEFAULT_WATER_ENHANCED
		and water_layers_mask == DEFAULT_WATER_LAYERS_MASK
		and is_equal_approx(water_quantize_levels, DEFAULT_WATER_QUANTIZE_LEVELS)
		and is_equal_approx(caustics_strength, DEFAULT_CAUSTICS_STRENGTH)
		and is_equal_approx(ripple_strength, DEFAULT_RIPPLE_STRENGTH)
		and is_equal_approx(shore_foam_rings, DEFAULT_SHORE_FOAM_RINGS)
		and is_equal_approx(bed_refraction_strength, DEFAULT_BED_REFRACTION_STRENGTH)
		and is_equal_approx(water_wave_amp, DEFAULT_WATER_WAVE_AMP)
		and wake_trail_budget == DEFAULT_WAKE_TRAIL_BUDGET
	)


## Deterministic 3-harmonic wave elevation matching shader eval_water_wave_z verbatim.
static func compute_water_wave_offset(world_xy: Vector2, time_sec: float, amp: float) -> float:
	if not is_finite(amp) or amp <= 1e-5 or not is_finite(world_xy.x) or not is_finite(world_xy.y) or not is_finite(time_sec):
		return 0.0
	var w1: float = sin(world_xy.x * 0.095 + world_xy.y * 0.055 - time_sec * 1.65) * 0.52
	var w2: float = sin(-world_xy.x * 0.060 + world_xy.y * 0.130 + time_sec * 1.20) * 0.31
	var w3: float = cos(world_xy.x * 0.175 - world_xy.y * 0.115 - time_sec * 2.35) * 0.17
	return (w1 + w2 + w3) * amp


## Sample water surface world Z at world_xy and time_sec (negative uses current terrain time).
func sample_water_wave_z(world_xy: Vector2, time_sec: float = -1.0) -> float:
	var t: float = (_time_sec if animate_water else 0.0) if time_sec < 0.0 else time_sec
	return _water_level_z + compute_water_wave_offset(world_xy, t, water_wave_amp)


# ---- v1.6.5 F1: Zero-VRAM Unified Air Force Field & Interactive Pixel Grass ----

static func _deterministic_phase_from_id(id: String) -> float:
	var h: int = 2166136261
	var bytes: PackedByteArray = id.to_utf8_buffer()
	for b in bytes:
		h = ((h ^ int(b)) * 16777619) & 0x7fffffff
	return float(h % 6283) / 1000.0


## Exact ground-effect multiplier: 1.0 at alt == 0, strictly decreasing with altitude.
static func compute_rotor_ground_effect(alt_vox: float, ge_height_vox: float) -> float:
	var alt: float = maxf(0.0, alt_vox) if is_finite(alt_vox) else 0.0
	var h: float = maxf(0.5, ge_height_vox) if is_finite(ge_height_vox) else 28.0
	var ratio: float = alt / h
	return 1.0 / (1.0 + ratio * ratio)


func _reset_foliage_defaults() -> void:
	grass_enhanced = DEFAULT_GRASS_ENHANCED
	grass_density = DEFAULT_GRASS_DENSITY
	grass_blade_height_px = DEFAULT_GRASS_BLADE_HEIGHT_PX
	grass_bend_gain = DEFAULT_GRASS_BEND_GAIN
	wind_vec_xy = DEFAULT_WIND_VEC_XY
	wind_gust_strength = DEFAULT_WIND_GUST_STRENGTH
	wind_gust_freq = DEFAULT_WIND_GUST_FREQ


func _is_foliage_default() -> bool:
	return (
		grass_enhanced == DEFAULT_GRASS_ENHANCED
		and is_equal_approx(grass_density, DEFAULT_GRASS_DENSITY)
		and is_equal_approx(grass_blade_height_px, DEFAULT_GRASS_BLADE_HEIGHT_PX)
		and is_equal_approx(grass_bend_gain, DEFAULT_GRASS_BEND_GAIN)
		and wind_vec_xy.is_equal_approx(DEFAULT_WIND_VEC_XY)
		and is_equal_approx(wind_gust_strength, DEFAULT_WIND_GUST_STRENGTH)
		and is_equal_approx(wind_gust_freq, DEFAULT_WIND_GUST_FREQ)
	)


func _rebuild_air_field_packed() -> void:
	if _rotor_pos_alt_str.size() != AIR_MAX_ROTORS:
		_rotor_pos_alt_str.resize(AIR_MAX_ROTORS)
	if _rotor_rad_ge_ph.size() != AIR_MAX_ROTORS:
		_rotor_rad_ge_ph.resize(AIR_MAX_ROTORS)
	_rotor_pos_alt_str.fill(Vector4.ZERO)
	_rotor_rad_ge_ph.fill(Vector4.ZERO)
	_rotor_ranked_ids.clear()

	var ranked: Array[Dictionary] = []
	for id_k in _rotor_sources.keys():
		var s: Dictionary = _rotor_sources[id_k]
		var eff_strength: float = maxf(0.0, float(s["strength"])) * compute_rotor_ground_effect(float(s["alt_vox"]), float(s["ge_height_vox"]))
		ranked.append({
			"id": str(s["id"]),
			"eff_strength": eff_strength,
			"src": s,
		})
	ranked.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var ea: float = float(a["eff_strength"])
		var eb: float = float(b["eff_strength"])
		if ea != eb:
			return ea > eb
		return str(a["id"]) < str(b["id"])
	)

	_rotor_active_count = mini(ranked.size(), AIR_MAX_ROTORS)
	for i in range(_rotor_active_count):
		var s: Dictionary = ranked[i]["src"] as Dictionary
		var rpos: Vector2 = s["world_xy"]
		_rotor_pos_alt_str[i] = Vector4(rpos.x, rpos.y, float(s["alt_vox"]), float(s["strength"]))
		_rotor_rad_ge_ph[i] = Vector4(float(s["radius_vox"]), float(s["ge_height_vox"]), float(s["phase_off"]), clampf(float(s.get("flutter_amp", 0.22)), 0.0, 1.0))
		_rotor_ranked_ids.append(str(s["id"]))

	if _blast_pos_age_pow.size() != AIR_MAX_BLASTS:
		_blast_pos_age_pow.resize(AIR_MAX_BLASTS)
	if _blast_spd_wid_dec.size() != AIR_MAX_BLASTS:
		_blast_spd_wid_dec.resize(AIR_MAX_BLASTS)
	_blast_pos_age_pow.fill(Vector4.ZERO)
	_blast_spd_wid_dec.fill(Vector4.ZERO)

	var bcnt: int = mini(_blast_waves.size(), AIR_MAX_BLASTS)
	for i in range(bcnt):
		var b: Dictionary = _blast_waves[i]
		var bpos: Vector2 = b["world_xy"]
		_blast_pos_age_pow[i] = Vector4(bpos.x, bpos.y, float(b["age_sec"]), float(b["power"]))
		_blast_spd_wid_dec[i] = Vector4(float(b["speed_vox_s"]), float(b["ring_width_vox"]), float(b["decay_rate"]), 0.0)


func _sync_air_field_uniforms() -> void:
	if _material == null:
		return
	if _rotor_pos_alt_str.size() != AIR_MAX_ROTORS:
		_rotor_pos_alt_str.resize(AIR_MAX_ROTORS)
		_rotor_pos_alt_str.fill(Vector4.ZERO)
	if _rotor_rad_ge_ph.size() != AIR_MAX_ROTORS:
		_rotor_rad_ge_ph.resize(AIR_MAX_ROTORS)
		_rotor_rad_ge_ph.fill(Vector4.ZERO)
	if _blast_pos_age_pow.size() != AIR_MAX_BLASTS:
		_blast_pos_age_pow.resize(AIR_MAX_BLASTS)
		_blast_pos_age_pow.fill(Vector4.ZERO)
	if _blast_spd_wid_dec.size() != AIR_MAX_BLASTS:
		_blast_spd_wid_dec.resize(AIR_MAX_BLASTS)
		_blast_spd_wid_dec.fill(Vector4.ZERO)
	_material.set_shader_parameter("grass_enhanced", grass_enhanced)
	_material.set_shader_parameter("grass_density", clampf(grass_density, 0.0, 1.0))
	_material.set_shader_parameter("grass_blade_height_px", clampf(grass_blade_height_px, 1.0, 6.0))
	_material.set_shader_parameter("grass_bend_gain", clampf(grass_bend_gain, 0.0, 3.0))
	_material.set_shader_parameter("u_air_time_sec", _air_time_sec)
	_material.set_shader_parameter("u_wind_vec_xy", wind_vec_xy)
	_material.set_shader_parameter("u_wind_gust_strength", clampf(wind_gust_strength, 0.0, 3.0))
	_material.set_shader_parameter("u_wind_gust_freq", clampf(wind_gust_freq, 0.05, 4.0))
	_material.set_shader_parameter("u_rotor_count", mini(_rotor_active_count, AIR_MAX_ROTORS))
	_material.set_shader_parameter("u_rotor_pos_alt_str", _rotor_pos_alt_str)
	_material.set_shader_parameter("u_rotor_rad_ge_ph", _rotor_rad_ge_ph)
	_material.set_shader_parameter("u_blast_count", mini(_blast_waves.size(), AIR_MAX_BLASTS))
	_material.set_shader_parameter("u_blast_pos_age_pow", _blast_pos_age_pow)
	_material.set_shader_parameter("u_blast_spd_wid_dec", _blast_spd_wid_dec)


## Register or update a rotor downwash source. Rejects empty/whitespace id or NaN/Inf.
func register_rotor_downwash_source(
	id: String,
	world_xy: Vector2,
	alt_vox: float,
	strength: float,
	radius_vox: float = 42.0,
	ge_height_vox: float = 28.0,
	flutter_amp: float = 0.22
) -> bool:
	var clean_id: String = id.strip_edges()
	if clean_id.is_empty():
		return false
	if (
		not is_finite(world_xy.x)
		or not is_finite(world_xy.y)
		or not is_finite(alt_vox)
		or not is_finite(strength)
		or not is_finite(radius_vox)
		or not is_finite(ge_height_vox)
		or not is_finite(flutter_amp)
	):
		return false
	_rotor_sources[clean_id] = {
		"id": clean_id,
		"world_xy": world_xy,
		"alt_vox": maxf(0.0, alt_vox),
		"strength": maxf(0.0, strength),
		"radius_vox": maxf(1.0, radius_vox),
		"ge_height_vox": maxf(0.5, ge_height_vox),
		"phase_off": _deterministic_phase_from_id(clean_id),
		"flutter_amp": clampf(flutter_amp, 0.0, 1.0),
	}
	_rebuild_air_field_packed()
	_sync_air_field_uniforms()
	_request_redraw()
	return true


## Register or update a zero-flutter radial brush-parting source (e.g. ground units/boulders).
func register_brush_parting_source(
	id: String,
	world_xy: Vector2,
	radius_vox: float = 10.0,
	strength: float = 2.4
) -> bool:
	return register_rotor_downwash_source(id, world_xy, 0.0, strength, radius_vox, 28.0, 0.0)


## Remove a rotor downwash source and re-rank remaining sources immediately.
func unregister_rotor_downwash_source(id: String) -> void:
	var clean_id: String = id.strip_edges()
	if _rotor_sources.erase(clean_id):
		_rebuild_air_field_packed()
		_sync_air_field_uniforms()
		_request_redraw()


## Trigger an expanding radial blast shockwave ring (max 8 active, evicts oldest).
func trigger_blast_shockwave(
	world_xy: Vector2,
	power: float = 4.0,
	speed_vox_s: float = 95.0,
	ring_width_vox: float = 14.0,
	decay_rate: float = 1.65
) -> bool:
	if (
		not is_finite(world_xy.x)
		or not is_finite(world_xy.y)
		or not is_finite(power)
		or not is_finite(speed_vox_s)
		or not is_finite(ring_width_vox)
		or not is_finite(decay_rate)
	):
		return false
	if power <= 0.0:
		return false
	if _blast_waves.size() >= AIR_MAX_BLASTS:
		_blast_waves.pop_front()
	_blast_waves.append({
		"world_xy": world_xy,
		"age_sec": 0.0,
		"power": power,
		"speed_vox_s": maxf(1.0, speed_vox_s),
		"ring_width_vox": maxf(1.0, ring_width_vox),
		"decay_rate": maxf(0.0, decay_rate),
	})
	_rebuild_air_field_packed()
	_sync_air_field_uniforms()
	_request_redraw()
	return true


## Advance air field time and active blast rings, expiring faded shockwaves.
func step_air_field(delta: float) -> void:
	var dt: float = clampf(delta if is_finite(delta) else 0.0, 0.0, 0.25)
	if animate_air_field:
		_air_time_sec += dt
	if not _blast_waves.is_empty():
		var kept: Array[Dictionary] = []
		for b in _blast_waves:
			var new_age: float = float(b["age_sec"]) + dt
			var decay: float = maxf(0.0, float(b["decay_rate"]))
			if new_age <= AIR_BLAST_MAX_AGE_SEC and exp(-new_age * decay) >= AIR_BLAST_MIN_ENV:
				b["age_sec"] = new_age
				kept.append(b)
		_blast_waves = kept
	_rebuild_air_field_packed()
	_sync_air_field_uniforms()
	if _loaded and (grass_enhanced or not _rotor_sources.is_empty() or not _blast_waves.is_empty()):
		queue_redraw()


## Clear all rotor downwash sources and blast rings and reset air field time to 0.
func clear_air_field() -> void:
	_rotor_sources.clear()
	_rotor_ranked_ids.clear()
	_rotor_active_count = 0
	_blast_waves.clear()
	_air_time_sec = 0.0
	_rebuild_air_field_packed()
	_sync_air_field_uniforms()
	_request_redraw()


## Return air field manager diagnostics (0 B VRAM — uniform arrays only).
func get_air_field_stats() -> Dictionary:
	return {
		"rotor_count": mini(_rotor_active_count, AIR_MAX_ROTORS),
		"blast_count": mini(_blast_waves.size(), AIR_MAX_BLASTS),
		"ranked_rotor_ids": _rotor_ranked_ids.duplicate(),
		"air_time_sec": _air_time_sec,
		"grass_enhanced": grass_enhanced,
		"wind_vec_xy": wind_vec_xy,
	}


## Exact CPU mirror of shader eval_air_force_xy (uses _air_time_sec when time_sec < 0.0).
func sample_air_force_xy(world_xy: Vector2, time_sec: float = -1.0, phase_seed: float = 0.0) -> Vector2:
	if not is_finite(world_xy.x) or not is_finite(world_xy.y):
		return Vector2.ZERO
	var t: float = _air_time_sec if (not is_finite(time_sec) or time_sec < 0.0) else time_sec
	var ps: float = phase_seed if is_finite(phase_seed) else 0.0
	var ph: float = world_xy.x * 0.045 + world_xy.y * 0.031 + ps * TAU
	var gust: float = 1.0 + wind_gust_strength * (
		0.65 * sin(t * wind_gust_freq * TAU - ph)
		+ 0.35 * sin(t * wind_gust_freq * 11.7 + ph * 1.37)
	)
	var force: Vector2 = wind_vec_xy * maxf(0.0, gust)

	var rcnt: int = mini(_rotor_active_count, AIR_MAX_ROTORS)
	for i in range(rcnt):
		var p: Vector4 = _rotor_pos_alt_str[i]
		var rg: Vector4 = _rotor_rad_ge_ph[i]
		var strength: float = maxf(0.0, p.w)
		if strength <= 0.0:
			continue
		var ge: float = compute_rotor_ground_effect(p.z, rg.y)
		var safe_r: float = maxf(1.0, rg.x)
		var d := Vector2(world_xy.x - p.x, world_xy.y - p.y)
		var dist: float = d.length()
		var gauss: float = exp(-(dist * dist) / (safe_r * safe_r))
		var center_damp: float = smoothstep(0.0, 2.0, dist)
		var rad_dir: Vector2 = (d / dist) if dist > 1e-4 else Vector2.ZERO
		var f_amp: float = clampf(rg.w, 0.0, 1.0)
		var flutter: float = (1.0 + f_amp * sin(t * 34.0 + dist * 0.65 + ps * 12.5663706 + rg.z)) if f_amp > 1e-4 else 1.0
		force += rad_dir * (strength * ge * gauss * center_damp * flutter)

	var bcnt: int = mini(_blast_waves.size(), AIR_MAX_BLASTS)
	for i in range(bcnt):
		var bp: Vector4 = _blast_pos_age_pow[i]
		var bs: Vector4 = _blast_spd_wid_dec[i]
		var power: float = maxf(0.0, bp.w)
		if power <= 0.0:
			continue
		var age: float = maxf(0.0, bp.z)
		var d := Vector2(world_xy.x - bp.x, world_xy.y - bp.y)
		var dist: float = d.length()
		var ring_r: float = age * maxf(1.0, bs.x)
		var dr: float = (dist - ring_r) / maxf(1.0, bs.y)
		var env: float = exp(-(dr * dr)) * exp(-age * maxf(0.0, bs.z))
		var center_damp: float = smoothstep(0.0, 1.5, dist)
		var rad_dir: Vector2 = (d / dist) if dist > 1e-4 else Vector2.ZERO
		force += rad_dir * (power * env * center_damp)

	return force


# ---- v1.6.4 W3: Sailed-Path Turning Wake Manager ----

## Deterministically rank wake sources independent of input permutation.
static func rank_water_wake_sources(
	sources: Array[Dictionary],
	cam_center_xy: Vector2,
	max_slots: int = WAKE_MAX_ACTIVE,
	reserved_slots: int = WAKE_RESERVED_SLOTS
) -> Array[Dictionary]:
	if max_slots <= 0 or sources.is_empty():
		return []
	var cx: float = cam_center_xy.x if is_finite(cam_center_xy.x) else 0.0
	var cy: float = cam_center_xy.y if is_finite(cam_center_xy.y) else 0.0
	var cam_safe := Vector2(cx, cy)

	var reserved_list: Array[Dictionary] = []
	var normal_list: Array[Dictionary] = []
	for s in sources:
		var sid: String = str(s.get("id", ""))
		if sid.is_empty():
			continue
		var wp_v: Variant = s.get("world_xy", Vector2.ZERO)
		var wx: float = 0.0
		var wy: float = 0.0
		if wp_v is Vector2:
			var wv: Vector2 = wp_v as Vector2
			wx = wv.x if is_finite(wv.x) else 0.0
			wy = wv.y if is_finite(wv.y) else 0.0
		elif wp_v is Array and (wp_v as Array).size() >= 2:
			var wa: Array = wp_v as Array
			wx = float(wa[0]) if _is_finite_num(wa[0]) else 0.0
			wy = float(wa[1]) if _is_finite_num(wa[1]) else 0.0
		var spd_f: float = float(s.get("speed", 0.0)) if _is_finite_num(s.get("speed", 0.0)) else 0.0
		var flx_f: float = float(s.get("flux", 0.0)) if _is_finite_num(s.get("flux", 0.0)) else 0.0
		var dist: float = Vector2(wx, wy).distance_to(cam_safe)
		if not is_finite(dist):
			dist = 1e6
		var score: float = maxf(0.0, spd_f) * 2.0 + maxf(0.0, flx_f) * 1.5 - dist * 0.015
		if not is_finite(score):
			score = -1e9
		var item: Dictionary = {"score": score, "id": sid, "src": s}
		if bool(s.get("reserved", false)):
			reserved_list.append(item)
		else:
			normal_list.append(item)

	var cmp := func(a: Dictionary, b: Dictionary) -> bool:
		var sa: float = float(a["score"])
		var sb: float = float(b["score"])
		if sa != sb:
			return sa > sb
		return str(a["id"]) < str(b["id"])

	reserved_list.sort_custom(cmp)
	normal_list.sort_custom(cmp)

	var take_res: int = mini(maxi(0, reserved_slots), mini(max_slots, reserved_list.size()))
	var out: Array[Dictionary] = []
	for i in range(take_res):
		out.append(reserved_list[i]["src"] as Dictionary)

	if out.size() < max_slots:
		var remainder: Array[Dictionary] = []
		for i in range(take_res, reserved_list.size()):
			remainder.append(reserved_list[i])
		for item in normal_list:
			remainder.append(item)
		remainder.sort_custom(cmp)
		var rem_need: int = mini(max_slots - out.size(), remainder.size())
		for i in range(rem_need):
			out.append(remainder[i]["src"] as Dictionary)

	return out


func _push_wakes_to_material() -> void:
	if _material == null:
		return
	if _wake_head_xy_dir.size() != WAKE_MAX_ACTIVE:
		_wake_head_xy_dir.resize(WAKE_MAX_ACTIVE)
		_wake_head_xy_dir.fill(Vector4.ZERO)
	if _wake_params.size() != WAKE_MAX_ACTIVE:
		_wake_params.resize(WAKE_MAX_ACTIVE)
		_wake_params.fill(Vector4.ZERO)
	if _wake_meta.size() != WAKE_MAX_ACTIVE:
		_wake_meta.resize(WAKE_MAX_ACTIVE)
		_wake_meta.fill(Vector4.ZERO)
	_material.set_shader_parameter("u_wake_count", mini(_wake_active_count, WAKE_MAX_ACTIVE))
	_material.set_shader_parameter("u_wake_head_xy_dir", _wake_head_xy_dir)
	_material.set_shader_parameter("u_wake_params", _wake_params)
	_material.set_shader_parameter("u_wake_meta", _wake_meta)
	if _wake_trail_tex != null:
		_material.set_shader_parameter("u_wake_trail_tex", _wake_trail_tex)
	else:
		_material.set_shader_parameter("u_wake_trail_tex", null)


func _ensure_wake_gpu_texture() -> void:
	if _wake_trail_img == null:
		_wake_trail_img = Image.create(WAKE_MAX_TRAIL_PTS, WAKE_MAX_ACTIVE, false, Image.FORMAT_RGBAH)
		_wake_trail_img.fill(Color(0.0, 0.0, 1.0, 0.0))
	if _wake_trail_tex == null:
		_wake_trail_tex = ImageTexture.create_from_image(_wake_trail_img)
	_wake_vram_bytes = WAKE_MAX_TRAIL_PTS * WAKE_MAX_ACTIVE * 8


## Register or update a water wake source. Returns false for empty id or non-finite world_xy.
func register_water_wake_source(
	id: String,
	world_xy: Vector2,
	dir_xy: Vector2,
	speed: float,
	half_len: float = 8.0,
	half_w: float = 4.0,
	reserved: bool = false
) -> bool:
	if id.is_empty() or not is_finite(world_xy.x) or not is_finite(world_xy.y):
		return false
	var d: Vector2 = dir_xy
	if not is_finite(d.x) or not is_finite(d.y) or d.length_squared() <= 1e-8:
		d = Vector2(1.0, 0.0)
	else:
		d = d.normalized()
	var spd: float = maxf(0.0, speed) if is_finite(speed) else 0.0
	var hlen: float = clampf(half_len if is_finite(half_len) else 8.0, 0.5, 128.0)
	var hw: float = clampf(half_w if is_finite(half_w) else 4.0, 0.5, 64.0)

	var flux: float = clampf(spd / 12.0, 0.0, 4.0)
	if _wake_sources.has(id):
		var entry: Dictionary = _wake_sources[id]
		var prev_dir: Vector2 = entry["dir_xy"]
		var dot_p: float = clampf(prev_dir.dot(d), -1.0, 1.0)
		var turn_ang: float = acos(dot_p)
		flux = clampf(spd / 12.0 + turn_ang * (spd * 0.12 + 0.5), 0.0, 4.0)
		entry["world_xy"] = world_xy
		entry["dir_xy"] = d
		entry["speed"] = spd
		entry["half_len"] = hlen
		entry["half_w"] = hw
		entry["flux"] = flux
		entry["reserved"] = reserved
		entry["alive"] = true
		var trail: Array = entry["trail"]
		if trail.is_empty():
			trail.append({"xy": world_xy, "age": 0.0, "speed": spd})
	else:
		_wake_sources[id] = {
			"id": id,
			"world_xy": world_xy,
			"dir_xy": d,
			"speed": spd,
			"half_len": hlen,
			"half_w": hw,
			"flux": flux,
			"reserved": reserved,
			"alive": true,
			"fade_alpha": 0.0,
			"trail": [{"xy": world_xy, "age": 0.0, "speed": spd}],
		}
	_wake_dirty = true
	return true


## Mark a wake source dead so it fades out smoothly over WAKE_FADE_SEC.
func unregister_water_wake_source(id: String) -> void:
	if _wake_sources.has(id):
		var entry: Dictionary = _wake_sources[id]
		entry["alive"] = false
		_wake_dirty = true


## Advance sailed-path wake trails, rank top slots, apply smooth fading, and lazily upload GPU trail texture.
func step_water_wakes(delta: float) -> void:
	if _wake_sources.is_empty() and not _wake_dirty:
		return
	var dt: float = clampf(delta if is_finite(delta) else 0.0, 0.0, 0.25)
	var life: float = clampf(wake_trail_lifetime_sec, 1.0, 20.0)
	var spacing: float = clampf(wake_trail_spacing_vox, 0.20, 1.0)
	var budget: int = clampi(wake_trail_budget, 20, WAKE_MAX_TRAIL_PTS)
	var fade_step: float = dt / WAKE_FADE_SEC

	var all_sources: Array[Dictionary] = []
	for id_k in _wake_sources.keys():
		var entry: Dictionary = _wake_sources[id_k]
		var trail: Array = entry["trail"]
		var kept: Array = []
		for pt_v in trail:
			var pt: Dictionary = pt_v
			var new_age: float = float(pt["age"]) + dt
			if new_age <= life:
				pt["age"] = new_age
				kept.append(pt)
		if bool(entry["alive"]):
			var wxy: Vector2 = entry["world_xy"]
			var spd: float = float(entry["speed"])
			var need_head: bool = kept.is_empty()
			if not need_head:
				var last_xy: Vector2 = (kept[0] as Dictionary)["xy"]
				need_head = wxy.distance_to(last_xy) >= spacing
			if need_head:
				kept.push_front({"xy": wxy, "age": 0.0, "speed": spd})
			var base_flux: float = clampf(spd / 12.0, 0.0, 4.0)
			entry["flux"] = maxf(base_flux, float(entry["flux"]) * maxf(0.0, 1.0 - dt * 2.0))
		while kept.size() > budget:
			kept.pop_back()
		entry["trail"] = kept
		all_sources.append(entry)

	var ranked: Array[Dictionary] = rank_water_wake_sources(all_sources, camera_center_vs, WAKE_MAX_ACTIVE, WAKE_RESERVED_SLOTS)
	var top_ids: Dictionary = {}
	for r_entry in ranked:
		top_ids[str(r_entry["id"])] = true

	var remove_ids: Array[String] = []
	for id_k in _wake_sources.keys():
		var entry: Dictionary = _wake_sources[id_k]
		var target: float = 1.0 if (top_ids.has(str(id_k)) and bool(entry["alive"])) else 0.0
		var new_fade: float = move_toward(float(entry["fade_alpha"]), target, fade_step)
		entry["fade_alpha"] = new_fade
		if not bool(entry["alive"]) and new_fade <= 0.0:
			remove_ids.append(str(id_k))
	for rid in remove_ids:
		_wake_sources.erase(rid)

	var active_ranked: Array[Dictionary] = []
	for r_entry in ranked:
		if _wake_sources.has(str(r_entry["id"])):
			active_ranked.append(r_entry)

	_wake_active_count = mini(active_ranked.size(), WAKE_MAX_ACTIVE)
	_wake_ranked_ids.clear()
	var total_pts: int = 0
	var inv_life: float = 1.0 / maxf(0.5, life)

	if _wake_active_count > 0:
		_ensure_wake_gpu_texture()

	for s in range(WAKE_MAX_ACTIVE):
		if s < _wake_active_count:
			var entry: Dictionary = active_ranked[s]
			var head: Vector2 = entry["world_xy"]
			var d: Vector2 = entry["dir_xy"]
			var spd: float = float(entry["speed"])
			var hlen: float = float(entry["half_len"])
			var hw: float = float(entry["half_w"])
			var flux: float = float(entry["flux"])
			var fade: float = clampf(float(entry["fade_alpha"]), 0.0, 1.0)
			var trail: Array = entry["trail"]
			var pt_cnt: int = mini(trail.size(), budget)
			_wake_head_xy_dir[s] = Vector4(head.x, head.y, d.x, d.y)
			_wake_params[s] = Vector4(spd, hlen, hw, flux)
			_wake_meta[s] = Vector4(float(pt_cnt), fade, life, 0.0)
			_wake_ranked_ids.append(str(entry["id"]))
			total_pts += pt_cnt
			if _wake_trail_img != null:
				for k in range(pt_cnt):
					var pt: Dictionary = trail[k]
					var pxy: Vector2 = pt["xy"]
					var age_n: float = clampf(float(pt["age"]) * inv_life, 0.0, 1.0)
					var spd_n: float = clampf(float(pt["speed"]) / 24.0, 0.0, 1.0)
					_wake_trail_img.set_pixel(k, s, Color(pxy.x - head.x, pxy.y - head.y, age_n, spd_n))
		else:
			_wake_head_xy_dir[s] = Vector4.ZERO
			_wake_params[s] = Vector4.ZERO
			_wake_meta[s] = Vector4.ZERO

	_wake_active_trails_pts = total_pts
	if _wake_active_count > 0 and _wake_trail_img != null and _wake_trail_tex != null:
		_wake_trail_tex.update(_wake_trail_img)

	_wake_dirty = false
	_push_wakes_to_material()
	if _wake_active_count > 0:
		queue_redraw()


## Clear all wake sources and optionally release the lazy GPU trail texture.
func clear_water_wakes(release_gpu: bool = false) -> void:
	_wake_sources.clear()
	_wake_ranked_ids.clear()
	_wake_active_count = 0
	_wake_active_trails_pts = 0
	_wake_dirty = false
	_wake_head_xy_dir.resize(WAKE_MAX_ACTIVE)
	_wake_head_xy_dir.fill(Vector4.ZERO)
	_wake_params.resize(WAKE_MAX_ACTIVE)
	_wake_params.fill(Vector4.ZERO)
	_wake_meta.resize(WAKE_MAX_ACTIVE)
	_wake_meta.fill(Vector4.ZERO)
	if release_gpu:
		_wake_trail_img = null
		_wake_trail_tex = null
		_wake_vram_bytes = 0
	_push_wakes_to_material()
	_request_redraw()


## Return wake manager diagnostics including lazy GPU VRAM overhead.
func get_water_wake_stats() -> Dictionary:
	return {
		"source_count": _wake_sources.size(),
		"active_count": _wake_active_count,
		"vram_bytes": _wake_vram_bytes,
		"trail_budget": wake_trail_budget,
		"ranked_ids": _wake_ranked_ids.duplicate(),
		"active_trails_pts": _wake_active_trails_pts,
	}


func _sync_biome_uniforms(bcols: Dictionary = {}) -> void:
	if _material == null:
		return
	var preset: Dictionary = BIOME_PRESETS.get(_biome, BIOME_PRESETS["temperate"])
	_material.set_shader_parameter("biome_c0", _arr_to_vec3(bcols.get("c0", null), preset["c0"]))
	_material.set_shader_parameter("biome_c1", _arr_to_vec3(bcols.get("c1", null), preset["c1"]))
	_material.set_shader_parameter("biome_c2", _arr_to_vec3(bcols.get("c2", null), preset["c2"]))
	_material.set_shader_parameter("biome_c3", _arr_to_vec3(bcols.get("c3", null), preset["c3"]))
	_material.set_shader_parameter("water_shallow_rgb", preset["water_shallow"])
	_material.set_shader_parameter("water_deep_rgb", preset["water_deep"])
	_material.set_shader_parameter("foam_rgb", preset["foam"])
	_material.set_shader_parameter("strata_dark_rgb", preset["strata_dark"])


func _sync_grid_uniforms() -> void:
	if _material == null or not _loaded:
		return
	_material.set_shader_parameter("heights_wet_tex", _height_wet_tex)
	_material.set_shader_parameter("splat_tex", _splat_tex)
	_material.set_shader_parameter("scorch_tex", _scorch_tex)
	_material.set_shader_parameter("map_min_xy", Vector2(-_world_half_w, -_world_half_d))
	_material.set_shader_parameter("map_size_xy", Vector2(float(_grid_w - 1) * _cell_size, float(_grid_h - 1) * _cell_size))
	_material.set_shader_parameter("grid_dims", Vector2(float(_grid_w), float(_grid_h)))
	_material.set_shader_parameter("cell_size_vox", _cell_size)
	_material.set_shader_parameter("z_min_vox", _z_min_vox)
	_material.set_shader_parameter("z_max_vox", _z_max_vox)
	_material.set_shader_parameter("water_level_z", _water_level_z)
	_sync_pyramid_uniforms()
	_sync_tactical_uniforms()


func _sync_pyramid_uniforms() -> void:
	if _material == null:
		return
	var active: bool = use_height_pyramid and _loaded and _pyr_l1_tex != null and _pyr_l2_tex != null
	_material.set_shader_parameter("use_height_pyramid", active)
	if _pyr_l1_tex != null:
		_material.set_shader_parameter("pyr_l1_tex", _pyr_l1_tex)
	if _pyr_l2_tex != null:
		_material.set_shader_parameter("pyr_l2_tex", _pyr_l2_tex)
	_material.set_shader_parameter("pyr_l1_dims", Vector2(float(_pyr_l1_w), float(_pyr_l1_h)))
	_material.set_shader_parameter("pyr_l2_dims", Vector2(float(_pyr_l2_w), float(_pyr_l2_h)))


func _rebuild_pyramid_full() -> void:
	if _grid_w < 2 or _grid_h < 2 or _heights.size() != _grid_w * _grid_h:
		return
	var lw: int = maxi(1, int(ceili(float(_grid_w - 1) / float(PYR_B1))))
	var lh: int = maxi(1, int(ceili(float(_grid_h - 1) / float(PYR_B1))))
	var cw: int = maxi(1, int(ceili(float(lw) / float(PYR_B2))))
	var ch: int = maxi(1, int(ceili(float(lh) / float(PYR_B2))))
	var same_pyr: bool = (
		_pyr_l1_w == lw
		and _pyr_l1_h == lh
		and _pyr_l2_w == cw
		and _pyr_l2_h == ch
		and _pyr_l1_tex != null
		and _pyr_l1_img != null
		and _pyr_l2_tex != null
		and _pyr_l2_img != null
	)
	_pyr_l1_w = lw
	_pyr_l1_h = lh
	_pyr_l2_w = cw
	_pyr_l2_h = ch
	_pyr_l1_buf.resize(lw * lh)
	_pyr_l2_buf.resize(cw * ch)

	var has_water: bool = _water_level_z > NO_WATER_Z
	var gw_max: int = _grid_w - 1
	var gh_max: int = _grid_h - 1
	for by in range(lh):
		var y0: int = by * PYR_B1
		var y1: int = mini(gh_max, (by + 1) * PYR_B1)
		var l1_row: int = by * lw
		for bx in range(lw):
			var x0: int = bx * PYR_B1
			var x1: int = mini(gw_max, (bx + 1) * PYR_B1)
			var m: float = -INF
			for iy in range(y0, y1 + 1):
				var h_row: int = iy * _grid_w
				for ix in range(x0, x1 + 1):
					var idx: int = h_row + ix
					var hv: float = _heights[idx]
					if hv > m:
						m = hv
					if has_water and _wet_mask[idx] != 0 and _water_level_z > m:
						m = _water_level_z
			_pyr_l1_buf[l1_row + bx] = m + PYR_MARGIN

	for cy in range(ch):
		var by0: int = cy * PYR_B2
		var by1: int = mini(lh - 1, (cy + 1) * PYR_B2 - 1)
		var l2_row: int = cy * cw
		for cx in range(cw):
			var bx0: int = cx * PYR_B2
			var bx1: int = mini(lw - 1, (cx + 1) * PYR_B2 - 1)
			var m2: float = -INF
			for by in range(by0, by1 + 1):
				var l1_row: int = by * lw
				for bx in range(bx0, bx1 + 1):
					var v: float = _pyr_l1_buf[l1_row + bx]
					if v > m2:
						m2 = v
			_pyr_l2_buf[l2_row + cx] = m2

	var l1_bytes: PackedByteArray = _pyr_l1_buf.to_byte_array()
	var l2_bytes: PackedByteArray = _pyr_l2_buf.to_byte_array()
	if same_pyr:
		_pyr_l1_img.set_data(lw, lh, false, Image.FORMAT_RF, l1_bytes)
		_pyr_l1_tex.update(_pyr_l1_img)
		_pyr_l2_img.set_data(cw, ch, false, Image.FORMAT_RF, l2_bytes)
		_pyr_l2_tex.update(_pyr_l2_img)
	else:
		_pyr_l1_img = Image.create_from_data(lw, lh, false, Image.FORMAT_RF, l1_bytes)
		_pyr_l1_tex = ImageTexture.create_from_image(_pyr_l1_img)
		_pyr_l2_img = Image.create_from_data(cw, ch, false, Image.FORMAT_RF, l2_bytes)
		_pyr_l2_tex = ImageTexture.create_from_image(_pyr_l2_img)


func _rebuild_pyramid_region(px0: int, py0: int, px1: int, py1: int) -> void:
	if _pyr_l1_w <= 0 or _pyr_l1_h <= 0 or _pyr_l2_w <= 0 or _pyr_l2_h <= 0:
		return
	if _pyr_l1_img == null or _pyr_l1_tex == null or _pyr_l2_img == null or _pyr_l2_tex == null:
		return
	var cpx0: int = clampi(px0, 0, _grid_w - 1)
	var cpy0: int = clampi(py0, 0, _grid_h - 1)
	var cpx1: int = clampi(px1, cpx0, _grid_w - 1)
	var cpy1: int = clampi(py1, cpy0, _grid_h - 1)

	# Cover shared ×8 boundaries; maxi(0, ...) avoids GDScript constant-folded (-1) >> 3 parse error
	var bx0: int = clampi(maxi(0, cpx0 - 1) >> 3, 0, _pyr_l1_w - 1)
	var bx1: int = clampi(cpx1 >> 3, 0, _pyr_l1_w - 1)
	var by0: int = clampi(maxi(0, cpy0 - 1) >> 3, 0, _pyr_l1_h - 1)
	var by1: int = clampi(cpy1 >> 3, 0, _pyr_l1_h - 1)

	var has_water: bool = _water_level_z > NO_WATER_Z
	var gw_max: int = _grid_w - 1
	var gh_max: int = _grid_h - 1
	for by in range(by0, by1 + 1):
		var y0: int = by * PYR_B1
		var y1: int = mini(gh_max, (by + 1) * PYR_B1)
		var l1_row: int = by * _pyr_l1_w
		for bx in range(bx0, bx1 + 1):
			var x0: int = bx * PYR_B1
			var x1: int = mini(gw_max, (bx + 1) * PYR_B1)
			var m: float = -INF
			for iy in range(y0, y1 + 1):
				var h_row: int = iy * _grid_w
				for ix in range(x0, x1 + 1):
					var idx: int = h_row + ix
					var hv: float = _heights[idx]
					if hv > m:
						m = hv
					if has_water and _wet_mask[idx] != 0 and _water_level_z > m:
						m = _water_level_z
			_pyr_l1_buf[l1_row + bx] = m + PYR_MARGIN

	var cx0: int = clampi(bx0 >> 2, 0, _pyr_l2_w - 1)
	var cx1: int = clampi(bx1 >> 2, 0, _pyr_l2_w - 1)
	var cy0: int = clampi(by0 >> 2, 0, _pyr_l2_h - 1)
	var cy1: int = clampi(by1 >> 2, 0, _pyr_l2_h - 1)
	for cy in range(cy0, cy1 + 1):
		var rby0: int = cy * PYR_B2
		var rby1: int = mini(_pyr_l1_h - 1, (cy + 1) * PYR_B2 - 1)
		var l2_row: int = cy * _pyr_l2_w
		for cx in range(cx0, cx1 + 1):
			var rbx0: int = cx * PYR_B2
			var rbx1: int = mini(_pyr_l1_w - 1, (cx + 1) * PYR_B2 - 1)
			var m2: float = -INF
			for by in range(rby0, rby1 + 1):
				var l1_row: int = by * _pyr_l1_w
				for bx in range(rbx0, rbx1 + 1):
					var v: float = _pyr_l1_buf[l1_row + bx]
					if v > m2:
						m2 = v
			_pyr_l2_buf[l2_row + cx] = m2

	_pyr_l1_img.set_data(_pyr_l1_w, _pyr_l1_h, false, Image.FORMAT_RF, _pyr_l1_buf.to_byte_array())
	_pyr_l1_tex.update(_pyr_l1_img)
	_pyr_l2_img.set_data(_pyr_l2_w, _pyr_l2_h, false, Image.FORMAT_RF, _pyr_l2_buf.to_byte_array())
	_pyr_l2_tex.update(_pyr_l2_img)


## Return conservative 2-level height pyramid dimensions and VRAM overhead.
func get_pyramid_stats() -> Dictionary:
	var l1_bytes: int = _pyr_l1_buf.size() * 4
	var l2_bytes: int = _pyr_l2_buf.size() * 4
	return {
		"enabled": use_height_pyramid,
		"b1": PYR_B1,
		"b2": PYR_B2,
		"margin": PYR_MARGIN,
		"l1_dims": Vector2i(_pyr_l1_w, _pyr_l1_h),
		"l2_dims": Vector2i(_pyr_l2_w, _pyr_l2_h),
		"l1_bytes": l1_bytes,
		"l2_bytes": l2_bytes,
		"total_bytes": l1_bytes + l2_bytes,
	}


func _sync_tactical_uniforms() -> void:
	if _material == null:
		return
	if _fow_tex != null:
		_material.set_shader_parameter("fow_tex", _fow_tex)
	if _tread_tex != null:
		_material.set_shader_parameter("tread_tex", _tread_tex)
	_material.set_shader_parameter("fow_enabled", _fow_enabled)
	_material.set_shader_parameter("tread_enabled", _tread_enabled)
	_push_rings_to_material()


func _push_rings_to_material() -> void:
	if _material == null:
		return
	if _ring_pos_rad_w.size() != MAX_TACTICAL_RINGS:
		_ring_pos_rad_w.resize(MAX_TACTICAL_RINGS)
		_ring_pos_rad_w.fill(Vector4.ZERO)
	if _ring_col_style.size() != MAX_TACTICAL_RINGS:
		_ring_col_style.resize(MAX_TACTICAL_RINGS)
		_ring_col_style.fill(Vector4.ZERO)
	_material.set_shader_parameter("u_ring_count", mini(_tactical_rings.size(), MAX_TACTICAL_RINGS))
	_material.set_shader_parameter("u_ring_pos_rad_w", _ring_pos_rad_w)
	_material.set_shader_parameter("u_ring_col_style", _ring_col_style)


func _rebuild_ring_packed() -> void:
	_ring_pos_rad_w.resize(MAX_TACTICAL_RINGS)
	_ring_col_style.resize(MAX_TACTICAL_RINGS)
	var cnt: int = mini(_tactical_rings.size(), MAX_TACTICAL_RINGS)
	for i in range(MAX_TACTICAL_RINGS):
		if i < cnt:
			var entry: Dictionary = _tactical_rings[i]
			var p: Array = entry["pos_xy"]
			var c: Array = entry["color"]
			var alpha: float = absf(float(c[3])) if c.size() >= 4 else 1.0
			var dashed: bool = bool(entry.get("dashed", false))
			_ring_pos_rad_w[i] = Vector4(float(p[0]), float(p[1]), float(entry["radius_vox"]), float(entry["width_vox"]))
			_ring_col_style[i] = Vector4(float(c[0]), float(c[1]), float(c[2]), -alpha if dashed else alpha)
		else:
			_ring_pos_rad_w[i] = Vector4.ZERO
			_ring_col_style[i] = Vector4.ZERO


static func _validate_tactical_ring_entry(raw: Variant, strict_json: bool = false) -> Dictionary:
	if typeof(raw) != TYPE_DICTIONARY:
		return {"ok": false, "error": "ring entry must be a dictionary"}
	var d: Dictionary = raw as Dictionary
	var pos_v: Variant = d.get("pos_xy", null)
	var px: float = 0.0
	var py: float = 0.0
	if not strict_json and pos_v is Vector2:
		var pv: Vector2 = pos_v as Vector2
		if not (is_finite(pv.x) and is_finite(pv.y)):
			return {"ok": false, "error": "pos_xy entries must be finite numbers"}
		px = pv.x
		py = pv.y
	elif typeof(pos_v) == TYPE_ARRAY and (pos_v as Array).size() == 2:
		var pa: Array = pos_v as Array
		if not _is_finite_num(pa[0]) or not _is_finite_num(pa[1]):
			return {"ok": false, "error": "pos_xy entries must be finite numbers"}
		px = float(pa[0])
		py = float(pa[1])
	else:
		return {"ok": false, "error": "pos_xy must be a 2-element numeric array" if strict_json else "pos_xy must be a Vector2 or 2-element numeric array"}
	if absf(px) > MAX_WORLD_COORD or absf(py) > MAX_WORLD_COORD:
		return {"ok": false, "error": "pos_xy out of bounds [-8192..8192]"}

	var rad_v: Variant = d.get("radius_vox", null)
	if not _is_finite_num(rad_v):
		return {"ok": false, "error": "radius_vox must be a finite number"}
	var rad: float = float(rad_v)
	if rad <= 0.0 or rad > MAX_CRATER_RADIUS_VOX:
		return {"ok": false, "error": "radius_vox out of range (0.0..512.0]"}

	var w_vox: float = 1.5
	if d.has("width_vox"):
		var w_v: Variant = d["width_vox"]
		if not _is_finite_num(w_v):
			return {"ok": false, "error": "width_vox must be a finite number"}
		w_vox = float(w_v)
		if w_vox <= 0.0 or w_vox > MAX_RING_WIDTH_VOX:
			return {"ok": false, "error": "width_vox out of range (0.0..32.0]"}

	var col_v: Variant = d.get("color", null)
	var cr: float = 0.25
	var cg: float = 0.92
	var cb: float = 0.45
	var ca: float = 0.85
	var has_alpha: bool = false
	if not strict_json and col_v is Color:
		var cv: Color = col_v as Color
		if not (is_finite(cv.r) and is_finite(cv.g) and is_finite(cv.b) and is_finite(cv.a)):
			return {"ok": false, "error": "color entries must be finite numbers"}
		cr = cv.r
		cg = cv.g
		cb = cv.b
		ca = absf(cv.a)
		has_alpha = true
	elif typeof(col_v) == TYPE_ARRAY and ((col_v as Array).size() == 3 or (col_v as Array).size() == 4):
		var ca_arr: Array = col_v as Array
		if not _is_finite_num(ca_arr[0]) or not _is_finite_num(ca_arr[1]) or not _is_finite_num(ca_arr[2]):
			return {"ok": false, "error": "color entries must be finite numbers"}
		cr = float(ca_arr[0])
		cg = float(ca_arr[1])
		cb = float(ca_arr[2])
		if ca_arr.size() == 4:
			if not _is_finite_num(ca_arr[3]):
				return {"ok": false, "error": "color alpha must be a finite number"}
			ca = float(ca_arr[3])
			has_alpha = true
	elif not strict_json and not d.has("color"):
		pass
	else:
		return {"ok": false, "error": "color must be a 3- or 4-element numeric array" if strict_json else "color must be a Color or 3/4-element numeric array"}
	if cr < 0.0 or cr > 1.0 or cg < 0.0 or cg > 1.0 or cb < 0.0 or cb > 1.0 or ca < 0.0 or ca > 1.0:
		return {"ok": false, "error": "color components out of range [0.0..1.0]"}

	var dashed: bool = false
	if d.has("dashed"):
		if typeof(d["dashed"]) != TYPE_BOOL:
			return {"ok": false, "error": "dashed must be a boolean"}
		dashed = d["dashed"] as bool

	var out_col: Array = [cr, cg, cb, ca] if has_alpha else [cr, cg, cb]
	return {
		"ok": true,
		"dict": {
			"pos_xy": [px, py],
			"radius_vox": rad,
			"width_vox": w_vox,
			"color": out_col,
			"dashed": dashed,
		},
	}


func set_fow_enabled(enabled: bool) -> void:
	_fow_enabled = enabled
	if _material != null:
		_material.set_shader_parameter("fow_enabled", _fow_enabled)
	_request_redraw()


func is_fow_enabled() -> bool:
	return _fow_enabled


func clear_fow(initial_byte: int = 0) -> void:
	if not _loaded or _fow_buf.is_empty():
		return
	_fow_buf.fill(clampi(initial_byte, 0, 255))
	_fow_dirty = true
	_tactical_dirty = true
	_request_redraw()


func reveal_fow_circle(world_xy: Vector2, radius_vox: float, visible_val: int = 255) -> void:
	if not _loaded or _fow_buf.is_empty():
		return
	if not is_finite(world_xy.x) or not is_finite(world_xy.y) or not is_finite(radius_vox) or radius_vox <= 0.0:
		return
	var val: int = clampi(visible_val, 0, 255)
	var ix0: int = clampi(int(floor((world_xy.x - radius_vox + _world_half_w) / _cell_size)), 0, _grid_w - 1)
	var ix1: int = clampi(int(ceil((world_xy.x + radius_vox + _world_half_w) / _cell_size)), 0, _grid_w - 1)
	var iy0: int = clampi(int(floor((world_xy.y - radius_vox + _world_half_d) / _cell_size)), 0, _grid_h - 1)
	var iy1: int = clampi(int(ceil((world_xy.y + radius_vox + _world_half_d) / _cell_size)), 0, _grid_h - 1)
	var r2: float = radius_vox * radius_vox
	var changed: bool = false
	for iy in range(iy0, iy1 + 1):
		var wy: float = float(iy) * _cell_size - _world_half_d
		var dy: float = wy - world_xy.y
		var dy2: float = dy * dy
		var row_off: int = iy * _grid_w
		for ix in range(ix0, ix1 + 1):
			var wx: float = float(ix) * _cell_size - _world_half_w
			var dx: float = wx - world_xy.x
			if dx * dx + dy2 <= r2:
				var idx: int = row_off + ix
				if val > _fow_buf[idx]:
					_fow_buf[idx] = val
					changed = true
	if changed:
		_fow_dirty = true
		_tactical_dirty = true
		_request_redraw()


func decay_fow_visible_to_explored(explored_val: int = 128) -> void:
	if not _loaded or _fow_buf.is_empty():
		return
	var exp_v: int = clampi(explored_val, 1, 254)
	var changed: bool = false
	for i in range(_fow_buf.size()):
		if _fow_buf[i] > exp_v:
			_fow_buf[i] = exp_v
			changed = true
	if changed:
		_fow_dirty = true
		_tactical_dirty = true
		_request_redraw()


## Return FoW state at world_xy: 0 = SHROUD, 1 = EXPLORED, 2 = VISIBLE.
func get_fow_state(world_xy: Vector2) -> int:
	if not _loaded or _fow_buf.is_empty():
		return 2
	if not is_finite(world_xy.x) or not is_finite(world_xy.y):
		return 0
	var ix: int = clampi(int(round((world_xy.x + _world_half_w) / _cell_size)), 0, _grid_w - 1)
	var iy: int = clampi(int(round((world_xy.y + _world_half_d) / _cell_size)), 0, _grid_h - 1)
	var v: int = _fow_buf[iy * _grid_w + ix]
	if v >= 192:
		return 2
	elif v >= 64:
		return 1
	return 0


func _tread_cell_sizes() -> Vector2:
	var map_w: float = float(maxi(1, _grid_w - 1)) * _cell_size
	var map_d: float = float(maxi(1, _grid_h - 1)) * _cell_size
	return Vector2(map_w / float(maxi(1, _tread_w)), map_d / float(maxi(1, _tread_h)))


func _set_tread_cell_max(tx: int, ty: int, lvl: int) -> bool:
	var shift: int = (tx & 3) * 2
	var b_idx: int = ty * _tread_packed_w + (tx >> 2)
	var cur_b: int = _tread_buf[b_idx]
	var old_lvl: int = (cur_b >> shift) & 3
	var new_lvl: int = maxi(old_lvl, lvl)
	if new_lvl == old_lvl:
		return false
	_tread_buf[b_idx] = (cur_b & ~(3 << shift)) | (new_lvl << shift)
	return true


func stamp_tread_mark(world_xy: Vector2, radius_vox: float = 3.0, strength: float = 0.75, skip_flooded: bool = false) -> void:
	if not _loaded or _tread_buf.is_empty() or _tread_w <= 0 or _tread_h <= 0 or _tread_packed_w <= 0:
		return
	if not is_finite(world_xy.x) or not is_finite(world_xy.y) or not is_finite(radius_vox) or not is_finite(strength):
		return
	if radius_vox <= 0.0 or strength <= 0.0:
		return
	var lvl: int = clampi(int(round(clampf(strength, 0.0, 1.0) * 3.0)), 0, 3)
	if lvl <= 0:
		return
	var cs: Vector2 = _tread_cell_sizes()
	var tcx: float = maxf(1e-4, cs.x)
	var tcy: float = maxf(1e-4, cs.y)
	var changed: bool = false
	if _is_world_in_bounds(world_xy) and (not skip_flooded or not is_flooded(world_xy.x, world_xy.y)):
		var ctx: int = clampi(int(floor((world_xy.x + _world_half_w) / tcx)), 0, _tread_w - 1)
		var cty: int = clampi(int(floor((world_xy.y + _world_half_d) / tcy)), 0, _tread_h - 1)
		if _set_tread_cell_max(ctx, cty, lvl):
			changed = true
	var r2: float = radius_vox * radius_vox
	var tx0: int = clampi(int(floor((world_xy.x - radius_vox + _world_half_w) / tcx)), 0, _tread_w - 1)
	var tx1: int = clampi(int(floor((world_xy.x + radius_vox + _world_half_w) / tcx)), 0, _tread_w - 1)
	var ty0: int = clampi(int(floor((world_xy.y - radius_vox + _world_half_d) / tcy)), 0, _tread_h - 1)
	var ty1: int = clampi(int(floor((world_xy.y + radius_vox + _world_half_d) / tcy)), 0, _tread_h - 1)
	for ty in range(ty0, ty1 + 1):
		var cwy: float = -_world_half_d + (float(ty) + 0.5) * tcy
		var dy: float = cwy - world_xy.y
		var dy2: float = dy * dy
		for tx in range(tx0, tx1 + 1):
			var cwx: float = -_world_half_w + (float(tx) + 0.5) * tcx
			var dx: float = cwx - world_xy.x
			if dx * dx + dy2 <= r2:
				if skip_flooded and is_flooded(cwx, cwy):
					continue
				if _set_tread_cell_max(tx, ty, lvl):
					changed = true
	if changed:
		_tread_dirty = true
		_tactical_dirty = true
		_request_redraw()


## Stamp a dry-guarded scorch decal directly into existing `_scorch_buf`/`_scorch_tex` (+0 B VRAM).
func stamp_scorch_mark(world_xy: Vector2, radius_vox: float = 10.0, strength: float = 0.75) -> bool:
	if not _loaded or _scorch_buf.is_empty() or _grid_w <= 0 or _grid_h <= 0:
		return false
	if (
		not is_finite(world_xy.x)
		or not is_finite(world_xy.y)
		or absf(world_xy.x) > MAX_WORLD_COORD
		or absf(world_xy.y) > MAX_WORLD_COORD
		or not is_finite(radius_vox)
		or radius_vox <= 0.0
		or radius_vox > MAX_CRATER_RADIUS_VOX
		or not is_finite(strength)
		or strength <= 0.0
	):
		return false

	var peak_s: float = clampf(strength, 0.0, 1.0)
	var peak_u8: int = clampi(int(round(255.0 * peak_s)), 0, 255)
	if peak_u8 <= 0:
		return false

	var has_water: bool = _water_level_z > NO_WATER_Z and not _wet_mask.is_empty()
	var ix0: int = clampi(int(floor((world_xy.x - radius_vox + _world_half_w) / _cell_size)), 0, _grid_w - 1)
	var ix1: int = clampi(int(ceil((world_xy.x + radius_vox + _world_half_w) / _cell_size)), 0, _grid_w - 1)
	var iy0: int = clampi(int(floor((world_xy.y - radius_vox + _world_half_d) / _cell_size)), 0, _grid_h - 1)
	var iy1: int = clampi(int(ceil((world_xy.y + radius_vox + _world_half_d) / _cell_size)), 0, _grid_h - 1)

	var inv_r: float = 1.0 / maxf(1e-4, radius_vox)
	var matched_any: bool = false
	var changed: bool = false
	for iy in range(iy0, iy1 + 1):
		var wy: float = float(iy) * _cell_size - _world_half_d
		var dy: float = wy - world_xy.y
		var dy2: float = dy * dy
		var row_off: int = iy * _grid_w
		for ix in range(ix0, ix1 + 1):
			var wx: float = float(ix) * _cell_size - _world_half_w
			var dx: float = wx - world_xy.x
			var dist: float = sqrt(dx * dx + dy2)
			if dist > radius_vox:
				continue
			var idx: int = row_off + ix
			if has_water and _wet_mask[idx] != 0 and _heights[idx] < _water_level_z:
				continue
			matched_any = true
			var sc_val: int = clampi(int(round(255.0 * peak_s * (1.0 - dist * inv_r))), 0, 255)
			if sc_val > _scorch_buf[idx]:
				_scorch_buf[idx] = sc_val
				changed = true

	# Nearest-dry-vertex fallback so small radii (e.g. r < 5.66 on cs=8.0) on dry land never miss.
	if not matched_any and _is_world_in_bounds(world_xy) and not is_flooded(world_xy.x, world_xy.y):
		var fx: float = clampf((world_xy.x + _world_half_w) / _cell_size, 0.0, float(_grid_w - 1))
		var fy: float = clampf((world_xy.y + _world_half_d) / _cell_size, 0.0, float(_grid_h - 1))
		var c0x: int = clampi(int(floor(fx)), 0, _grid_w - 1)
		var c1x: int = mini(_grid_w - 1, c0x + 1)
		var c0y: int = clampi(int(floor(fy)), 0, _grid_h - 1)
		var c1y: int = mini(_grid_h - 1, c0y + 1)
		var best_idx: int = -1
		var best_d2: float = INF
		for cy in [c0y, c1y]:
			var wy: float = float(cy) * _cell_size - _world_half_d
			var dy: float = wy - world_xy.y
			for cx in [c0x, c1x]:
				var idx: int = cy * _grid_w + cx
				if has_water and _wet_mask[idx] != 0 and _heights[idx] < _water_level_z:
					continue
				var wx: float = float(cx) * _cell_size - _world_half_w
				var dx: float = wx - world_xy.x
				var d2: float = dx * dx + dy * dy
				if d2 < best_d2:
					best_d2 = d2
					best_idx = idx
		if best_idx >= 0:
			matched_any = true
			if peak_u8 > _scorch_buf[best_idx]:
				_scorch_buf[best_idx] = peak_u8
				changed = true

	if changed and _scorch_img != null and _scorch_tex != null:
		_scorch_img.set_data(_grid_w, _grid_h, false, Image.FORMAT_R8, _scorch_buf)
		_scorch_tex.update(_scorch_img)
		_request_redraw()
	return matched_any


## Clear all scorch marks in existing `_scorch_buf`/`_scorch_tex` (+0 B VRAM).
func clear_scorch_marks() -> void:
	if not _loaded or _scorch_buf.is_empty():
		return
	_scorch_buf.fill(0)
	if _scorch_img != null and _scorch_tex != null:
		_scorch_img.set_data(_grid_w, _grid_h, false, Image.FORMAT_R8, _scorch_buf)
		_scorch_tex.update(_scorch_img)
	_request_redraw()


func stamp_tread_segment(from_xy: Vector2, to_xy: Vector2, radius_vox: float = 3.0, strength: float = 0.75) -> void:
	if not _loaded or _tread_buf.is_empty() or _tread_w <= 0 or _tread_h <= 0:
		return
	if not is_finite(from_xy.x) or not is_finite(from_xy.y) or not is_finite(to_xy.x) or not is_finite(to_xy.y):
		return
	if not is_finite(radius_vox) or not is_finite(strength) or radius_vox <= 0.0 or strength <= 0.0:
		return
	var cs: Vector2 = _tread_cell_sizes()
	var step_d: float = maxf(0.1, 0.5 * minf(cs.x, cs.y))
	var dist: float = (to_xy - from_xy).length()
	var steps: int = clampi(int(ceil(dist / step_d)), 1, 4096)
	for i in range(steps + 1):
		stamp_tread_mark(from_xy.lerp(to_xy, float(i) / float(steps)), radius_vox, strength)


func clear_tread_marks() -> void:
	if not _loaded or _tread_buf.is_empty():
		return
	_tread_buf.fill(0)
	_tread_dirty = true
	_tactical_dirty = true
	_request_redraw()


func flush_tactical_textures() -> void:
	if _fow_dirty and _fow_img != null and _fow_tex != null:
		_fow_img.set_data(_grid_w, _grid_h, false, Image.FORMAT_R8, _fow_buf)
		_fow_tex.update(_fow_img)
		_fow_dirty = false
	if _tread_dirty and _tread_img != null and _tread_tex != null:
		_tread_img.set_data(_tread_packed_w, _tread_h, false, Image.FORMAT_R8, _tread_buf)
		_tread_tex.update(_tread_img)
		_tread_dirty = false
	_tactical_dirty = _fow_dirty or _tread_dirty


func set_tactical_rings(rings: Array) -> void:
	var canonical: Array = []
	for raw in rings:
		if canonical.size() >= MAX_TACTICAL_RINGS:
			break
		var check: Dictionary = _validate_tactical_ring_entry(raw, false)
		if bool(check["ok"]):
			canonical.append(check["dict"])
	_tactical_rings = canonical
	_rebuild_ring_packed()
	_push_rings_to_material()
	_request_redraw()


func clear_tactical_rings() -> void:
	_tactical_rings.clear()
	_rebuild_ring_packed()
	_push_rings_to_material()
	_request_redraw()


func _sync_all_uniforms() -> void:
	_sync_camera_uniforms()
	_sync_lighting_uniforms()
	_sync_water_uniforms()
	_sync_air_field_uniforms()
	_push_searchlights_to_material()
	_push_tactical_waves_to_material()
	_sync_vpl_uniforms()
	if _loaded:
		_sync_grid_uniforms()
	else:
		_sync_pyramid_uniforms()
		_sync_tactical_uniforms()


## Load a `vsmap/1` JSON file with strict RFC-1950 validation.
func load_vsmap(path: String) -> Dictionary:
	if path.is_empty() or not FileAccess.file_exists(path):
		return {"ok": false, "error": "Map file not found: %s" % path}
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return {"ok": false, "error": "Failed to open map file: %s" % path}
	var txt: String = f.get_as_text()
	f.close()
	var parsed: Variant = JSON.parse_string(txt)
	if not (parsed is Dictionary):
		return {"ok": false, "error": "Invalid JSON object in map file: %s" % path}
	var res: Dictionary = load_vsmap_dict(parsed as Dictionary)
	if bool(res.get("ok", false)):
		_source_map_path = path
	return res


## Load a `vsmap/1` Dictionary with strict RFC-1950 `decompress_dynamic(expected + 1)` guards.
func load_vsmap_dict(data: Dictionary) -> Dictionary:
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
		return {"ok": false, "error": "heights Base64 length exceeds RFC-1950 cap"}
	var comp_h: PackedByteArray = Marshalls.base64_to_raw(h_b64)
	if comp_h.is_empty() or comp_h.size() > max_zlib_h:
		return {"ok": false, "error": "Compressed heights size invalid"}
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

	# Atomic commit after all checks pass
	_ensure_material()
	var n: int = gw * gd
	var inv_q10: float = 1.0 / float(Q10_SCALE)
	var spb := StreamPeerBuffer.new()
	spb.big_endian = false
	spb.data_array = raw_h

	var new_heights := PackedFloat32Array()
	new_heights.resize(n)
	var h_min: float = INF
	var h_max: float = -INF
	for i in range(n):
		var hv: float = float(spb.get_32()) * inv_q10
		new_heights[i] = hv
		if hv < h_min:
			h_min = hv
		if hv > h_max:
			h_max = hv

	var biome_key: String = str(data.get("biome", "temperate")).to_lower()
	if not BIOME_PRESETS.has(biome_key):
		biome_key = "temperate"
	var preset: Dictionary = BIOME_PRESETS[biome_key]
	var wl_q10: int = int(data.get("water_level_q10", int(round(float(preset["water_level_z"]) * float(Q10_SCALE)))))
	var wl_z: float = float(wl_q10) * inv_q10

	var new_wet := PackedByteArray()
	new_wet.resize(n)
	var new_hw := PackedFloat32Array()
	new_hw.resize(n * 2)
	var has_water: bool = wl_z > NO_WATER_Z
	for i in range(n):
		var hv: float = new_heights[i]
		var wv: int = 1 if (has_water and hv < wl_z) else 0
		new_wet[i] = wv
		new_hw[i * 2] = hv
		new_hw[i * 2 + 1] = float(wv)

	var new_scorch := PackedByteArray()
	new_scorch.resize(n)
	new_scorch.fill(0)

	var new_fow := PackedByteArray()
	new_fow.resize(n)
	new_fow.fill(0)

	var new_tread_w: int = clampi(((gw - 1) * 2 + 3) & ~3, 16, 256)
	var new_tread_h: int = clampi((gd - 1) * 2, 16, 256)
	var new_tread_packed_w: int = new_tread_w >> 2
	var new_tread := PackedByteArray()
	new_tread.resize(new_tread_packed_w * new_tread_h)
	new_tread.fill(0)

	var same_grid: bool = (_loaded and _grid_w == gw and _grid_h == gd and _height_wet_tex != null and _scorch_tex != null and _fow_tex != null)
	var same_tread: bool = (_loaded and _tread_w == new_tread_w and _tread_h == new_tread_h and _tread_packed_w == new_tread_packed_w and _tread_tex != null and _tread_img != null)
	var same_splat: bool = (_loaded and _splat_size == s_sz and _splat_tex != null)

	_biome = biome_key
	_grid_w = gw
	_grid_h = gd
	_splat_size = s_sz
	_cell_size = float(c_q10) * inv_q10
	_world_half_w = float(_grid_w - 1) * _cell_size * 0.5
	_world_half_d = float(_grid_h - 1) * _cell_size * 0.5
	_water_level_z = wl_z
	_z_min_vox = minf(h_min - 8.0, (wl_z - 8.0) if has_water else (h_min - 8.0))
	_z_max_vox = maxf(h_max + 4.0, (wl_z + 8.0) if has_water else (h_max + 4.0))
	_heights = new_heights
	_wet_mask = new_wet
	_height_wet_buf = new_hw
	_scorch_buf = new_scorch
	_fow_buf = new_fow
	_tread_w = new_tread_w
	_tread_h = new_tread_h
	_tread_packed_w = new_tread_packed_w
	_tread_buf = new_tread
	_fow_dirty = false
	_tread_dirty = false
	_tactical_dirty = false
	_base_heights = new_heights.duplicate()
	_base_wet_mask = new_wet.duplicate()
	_base_z_min_vox = _z_min_vox
	_base_z_max_vox = _z_max_vox
	_crater_log.clear()
	_crater_count = 0
	_source_map_path = ""
	clear_point_lights()
	clear_searchlights()
	clear_tactical_waves()
	vpl_light_steps = DEFAULT_VPL_LIGHT_STEPS
	set_fow_enabled(false)
	clear_tactical_rings()
	clear_water_wakes(true)
	clear_air_field()

	var hw_bytes: PackedByteArray = _height_wet_buf.to_byte_array()
	var splat_bytes: PackedByteArray = raw_s.duplicate()
	if same_grid:
		_height_wet_img.set_data(_grid_w, _grid_h, false, Image.FORMAT_RGF, hw_bytes)
		_height_wet_tex.update(_height_wet_img)
		_scorch_img.set_data(_grid_w, _grid_h, false, Image.FORMAT_R8, _scorch_buf)
		_scorch_tex.update(_scorch_img)
		_fow_img.set_data(_grid_w, _grid_h, false, Image.FORMAT_R8, _fow_buf)
		_fow_tex.update(_fow_img)
	else:
		_height_wet_img = Image.create_from_data(_grid_w, _grid_h, false, Image.FORMAT_RGF, hw_bytes)
		_height_wet_tex = ImageTexture.create_from_image(_height_wet_img)
		_scorch_img = Image.create_from_data(_grid_w, _grid_h, false, Image.FORMAT_R8, _scorch_buf)
		_scorch_tex = ImageTexture.create_from_image(_scorch_img)
		_fow_img = Image.create_from_data(_grid_w, _grid_h, false, Image.FORMAT_R8, _fow_buf)
		_fow_tex = ImageTexture.create_from_image(_fow_img)

	if same_tread:
		_tread_img.set_data(_tread_packed_w, _tread_h, false, Image.FORMAT_R8, _tread_buf)
		_tread_tex.update(_tread_img)
	else:
		_tread_img = Image.create_from_data(_tread_packed_w, _tread_h, false, Image.FORMAT_R8, _tread_buf)
		_tread_tex = ImageTexture.create_from_image(_tread_img)

	if same_splat:
		_splat_img.set_data(_splat_size, _splat_size, false, Image.FORMAT_RGBA8, splat_bytes)
		_splat_tex.update(_splat_img)
	else:
		_splat_img = Image.create_from_data(_splat_size, _splat_size, false, Image.FORMAT_RGBA8, splat_bytes)
		_splat_tex = ImageTexture.create_from_image(_splat_img)

	_rebuild_pyramid_full()
	_vram_bytes = hw_bytes.size() + splat_bytes.size() + _scorch_buf.size() + _fow_buf.size() + _tread_buf.size() + (_pyr_l1_buf.size() * 4) + (_pyr_l2_buf.size() * 4)

	var lighting_raw: Variant = data.get("lighting", {})
	if lighting_raw is Dictionary:
		var ld: Dictionary = lighting_raw as Dictionary
		if ld.has("sun_az_deg"):
			sun_az_deg = float(ld["sun_az_deg"])
		if ld.has("sun_el_deg"):
			sun_elev_deg = float(ld["sun_el_deg"])
		if ld.has("shadow_strength"):
			shadow_strength = float(ld["shadow_strength"])
		if ld.has("shading_bands"):
			shading_bands = int(ld["shading_bands"])
		if ld.has("hue_shift_strength"):
			hue_shift_strength = float(ld["hue_shift_strength"])
		if ld.has("vpl_light_steps") and _is_finite_num(ld["vpl_light_steps"]):
			vpl_light_steps = clampi(int(ld["vpl_light_steps"]), 0, 32)

	var bcols: Dictionary = {}
	var bcols_raw: Variant = data.get("biome_colors", {})
	if bcols_raw is Dictionary:
		bcols = bcols_raw as Dictionary
	_biome_colors = bcols.duplicate(true)

	_loaded = true
	_sync_grid_uniforms()
	_sync_biome_uniforms(_biome_colors)
	_sync_lighting_uniforms()
	_sync_water_uniforms()
	_sync_air_field_uniforms()
	_sync_camera_uniforms()
	_request_redraw()
	return {
		"ok": true,
		"biome": _biome,
		"grid_w": _grid_w,
		"grid_h": _grid_h,
		"vram_bytes": _vram_bytes + _wake_vram_bytes,
		"water_level_z": _water_level_z,
	}


func _is_world_in_bounds(world_xy: Vector2) -> bool:
	return (
		world_xy.x >= -_world_half_w
		and world_xy.x <= _world_half_w
		and world_xy.y >= -_world_half_d
		and world_xy.y <= _world_half_d
	)


## Bilinear height sample in voxel units.
func sample_height(wx: float, wy: float) -> float:
	if not _loaded or _heights.is_empty():
		return 0.0
	var gx: float = clampf((wx + _world_half_w) / _cell_size, 0.0, float(_grid_w - 1))
	var gy: float = clampf((wy + _world_half_d) / _cell_size, 0.0, float(_grid_h - 1))
	var ix0: int = clampi(int(floor(gx)), 0, _grid_w - 1)
	var iy0: int = clampi(int(floor(gy)), 0, _grid_h - 1)
	var ix1: int = mini(ix0 + 1, _grid_w - 1)
	var iy1: int = mini(iy0 + 1, _grid_h - 1)
	var tx: float = gx - float(ix0)
	var ty: float = gy - float(iy0)
	var h00: float = _heights[iy0 * _grid_w + ix0]
	var h10: float = _heights[iy0 * _grid_w + ix1]
	var h01: float = _heights[iy1 * _grid_w + ix0]
	var h11: float = _heights[iy1 * _grid_w + ix1]
	return lerpf(lerpf(h00, h10, tx), lerpf(h01, h11, tx), ty)


## Returns true if the cell at `(wx, wy)` is connected to the river/water basin and submerged.
func is_flooded(wx: float, wy: float) -> bool:
	if not _loaded or _wet_mask.is_empty() or _water_level_z <= NO_WATER_Z:
		return false
	var ix: int = clampi(int(round((wx + _world_half_w) / _cell_size)), 0, _grid_w - 1)
	var iy: int = clampi(int(round((wy + _world_half_d) / _cell_size)), 0, _grid_h - 1)
	var idx: int = iy * _grid_w + ix
	return _wet_mask[idx] != 0 and _heights[idx] < _water_level_z


## Deform terrain in-place with a crater bowl, subtle rim, scorch mark, and local river BFS flood.
func carve_crater(world_xy: Vector2, radius_vox: float, depth_vox: float, rim_vox: float = 1.5, emit_shockwave: bool = false) -> Dictionary:
	if (
		not _loaded
		or _heights.is_empty()
		or not is_finite(world_xy.x)
		or not is_finite(world_xy.y)
		or absf(world_xy.x) > MAX_WORLD_COORD
		or absf(world_xy.y) > MAX_WORLD_COORD
		or not is_finite(radius_vox)
		or radius_vox <= 0.0
		or radius_vox > MAX_CRATER_RADIUS_VOX
		or not is_finite(depth_vox)
		or depth_vox <= 0.0
		or depth_vox > MAX_CRATER_DEPTH_VOX
		or not is_finite(rim_vox)
		or rim_vox < 0.0
		or rim_vox > MAX_CRATER_RIM_VOX
	):
		return {"ok": false, "breached_water": false, "flooded_cells": 0, "dirty_rect": Rect2i(), "update_ms": 0.0}

	var outer_r: float = radius_vox * 1.35
	var ix0: int = clampi(int(floor((world_xy.x - outer_r + _world_half_w) / _cell_size)), 0, _grid_w - 1)
	var ix1: int = clampi(int(ceil((world_xy.x + outer_r + _world_half_w) / _cell_size)), 0, _grid_w - 1)
	var iy0: int = clampi(int(floor((world_xy.y - outer_r + _world_half_d) / _cell_size)), 0, _grid_h - 1)
	var iy1: int = clampi(int(ceil((world_xy.y + outer_r + _world_half_d) / _cell_size)), 0, _grid_h - 1)

	var inv_r: float = 1.0 / maxf(1e-4, radius_vox)
	var has_water: bool = _water_level_z > NO_WATER_Z
	var z_min_changed: bool = false
	var z_max_changed: bool = false
	var touched: int = 0

	for iy in range(iy0, iy1 + 1):
		var wy: float = float(iy) * _cell_size - _world_half_d
		var dy: float = wy - world_xy.y
		var row_off: int = iy * _grid_w
		for ix in range(ix0, ix1 + 1):
			var wx: float = float(ix) * _cell_size - _world_half_w
			var dx: float = wx - world_xy.x
			var rn: float = sqrt(dx * dx + dy * dy) * inv_r
			if rn >= 1.35:
				continue
			var idx: int = row_off + ix
			touched += 1
			if rn < 1.0:
				var bowl: float = pow(1.0 - rn * rn, 1.5)
				var nh: float = minf(_heights[idx], maxf(-56.0, _heights[idx] - depth_vox * bowl))
				_heights[idx] = nh
				_height_wet_buf[idx * 2] = nh
				if nh - 4.0 < _z_min_vox:
					_z_min_vox = nh - 4.0
					z_min_changed = true
				if nh + 4.0 > _z_max_vox:
					_z_max_vox = nh + 4.0
					z_max_changed = true
			elif rim_vox > 0.001:
				var rim_u: float = (rn - 1.0) / 0.35
				var nh: float = maxf(_heights[idx], minf(180.0, _heights[idx] + rim_vox * (4.0 * rim_u * (1.0 - rim_u))))
				_heights[idx] = nh
				_height_wet_buf[idx * 2] = nh
				if nh - 4.0 < _z_min_vox:
					_z_min_vox = nh - 4.0
					z_min_changed = true
				if nh + 4.0 > _z_max_vox:
					_z_max_vox = nh + 4.0
					z_max_changed = true
				if has_water and nh >= _water_level_z:
					_wet_mask[idx] = 0
					_height_wet_buf[idx * 2 + 1] = 0.0
			if rn < 1.25:
				var sc_val: int = clampi(int(round(255.0 * (1.0 - rn / 1.25))), 0, 255)
				if sc_val > _scorch_buf[idx]:
					_scorch_buf[idx] = sc_val

	if touched == 0:
		return {
			"ok": false,
			"breached_water": false,
			"flooded_cells": 0,
			"dirty_rect": Rect2i(),
			"update_ms": 0.0,
			"crater_count": _crater_count,
		}

	# Local topological BFS flood propagation from existing neighboring wet cells only.
	var px0: int = ix0
	var px1: int = ix1
	var py0: int = iy0
	var py1: int = iy1
	var breached_water: bool = false
	var flooded_cells: int = 0
	if has_water:
		var bx0: int = maxi(0, ix0 - 1)
		var bx1: int = mini(_grid_w - 1, ix1 + 1)
		var by0: int = maxi(0, iy0 - 1)
		var by1: int = mini(_grid_h - 1, iy1 + 1)
		var queue: Array[Vector2i] = []
		for iy in range(by0, by1 + 1):
			var row_off: int = iy * _grid_w
			for ix in range(bx0, bx1 + 1):
				var idx: int = row_off + ix
				if _wet_mask[idx] != 0 and _heights[idx] < _water_level_z:
					queue.append(Vector2i(ix, iy))
		const DIRS: Array[Vector2i] = [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]
		var head: int = 0
		while head < queue.size():
			var cur: Vector2i = queue[head]
			head += 1
			for d4 in DIRS:
				var nx: int = cur.x + d4.x
				var ny: int = cur.y + d4.y
				if nx < 0 or nx >= _grid_w or ny < 0 or ny >= _grid_h:
					continue
				var nidx: int = ny * _grid_w + nx
				if _wet_mask[nidx] == 0 and _heights[nidx] < _water_level_z:
					_wet_mask[nidx] = 1
					_height_wet_buf[nidx * 2 + 1] = 1.0
					if nx < px0:
						px0 = nx
					if nx > px1:
						px1 = nx
					if ny < py0:
						py0 = ny
					if ny > py1:
						py1 = ny
					breached_water = true
					flooded_cells += 1
					queue.append(Vector2i(nx, ny))

	# Clear 2-bit tread marks strictly inside the crater bowl (world_xy ± radius_vox)
	var tread_changed: bool = false
	if _tread_w > 0 and _tread_h > 0 and _tread_packed_w > 0 and not _tread_buf.is_empty():
		var cs_t: Vector2 = _tread_cell_sizes()
		var tcx: float = maxf(1e-4, cs_t.x)
		var tcy: float = maxf(1e-4, cs_t.y)
		var tr2: float = radius_vox * radius_vox
		var tx0: int = clampi(int(floor((world_xy.x - radius_vox + _world_half_w) / tcx)), 0, _tread_w - 1)
		var tx1: int = clampi(int(floor((world_xy.x + radius_vox + _world_half_w) / tcx)), 0, _tread_w - 1)
		var ty0: int = clampi(int(floor((world_xy.y - radius_vox + _world_half_d) / tcy)), 0, _tread_h - 1)
		var ty1: int = clampi(int(floor((world_xy.y + radius_vox + _world_half_d) / tcy)), 0, _tread_h - 1)
		for ty in range(ty0, ty1 + 1):
			var cwy: float = -_world_half_d + (float(ty) + 0.5) * tcy
			var tdy: float = cwy - world_xy.y
			var tdy2: float = tdy * tdy
			var trow: int = ty * _tread_packed_w
			for tx in range(tx0, tx1 + 1):
				var cwx: float = -_world_half_w + (float(tx) + 0.5) * tcx
				var tdx: float = cwx - world_xy.x
				if tdx * tdx + tdy2 < tr2:
					var b_idx: int = trow + (tx >> 2)
					var mask: int = ~(3 << ((tx & 3) * 2))
					var old_b: int = _tread_buf[b_idx]
					var new_b: int = old_b & mask
					if new_b != old_b:
						_tread_buf[b_idx] = new_b
						tread_changed = true

	var t0: int = Time.get_ticks_usec()
	_rebuild_pyramid_region(px0, py0, px1, py1)
	_height_wet_img.set_data(_grid_w, _grid_h, false, Image.FORMAT_RGF, _height_wet_buf.to_byte_array())
	_height_wet_tex.update(_height_wet_img)
	_scorch_img.set_data(_grid_w, _grid_h, false, Image.FORMAT_R8, _scorch_buf)
	_scorch_tex.update(_scorch_img)
	if tread_changed and _tread_img != null and _tread_tex != null:
		_tread_img.set_data(_tread_packed_w, _tread_h, false, Image.FORMAT_R8, _tread_buf)
		_tread_tex.update(_tread_img)
		_tread_dirty = false
		_tactical_dirty = _fow_dirty
	if z_min_changed and _material != null:
		_material.set_shader_parameter("z_min_vox", _z_min_vox)
	if z_max_changed and _material != null:
		_material.set_shader_parameter("z_max_vox", _z_max_vox)
	var update_ms: float = float(Time.get_ticks_usec() - t0) / 1000.0

	_crater_count += 1
	_crater_log.append({
		"xy": [world_xy.x, world_xy.y],
		"radius_vox": radius_vox,
		"depth_vox": depth_vox,
		"rim_vox": rim_vox,
	})
	if emit_shockwave:
		trigger_blast_shockwave(world_xy, maxf(1.5, radius_vox * 0.22), 95.0, maxf(8.0, radius_vox * 0.65), 1.65)
	return {
		"ok": true,
		"breached_water": breached_water,
		"flooded_cells": flooded_cells,
		"dirty_rect": Rect2i(ix0, iy0, ix1 - ix0 + 1, iy1 - iy0 + 1),
		"update_ms": update_ms,
		"crater_count": _crater_count,
	}


## Forward projection matching `SpriteStack2D.gd` identically.
func world_to_canvas_pos(world_vs: Vector3) -> Vector2:
	var yaw_rad: float = deg_to_rad(camera_yaw_deg)
	var pitch_rad: float = deg_to_rad(clampf(pitch_deg, 15.0, 80.0))
	var cos_y: float = cos(yaw_rad)
	var sin_y: float = sin(yaw_rad)
	var squash_y: float = sin(pitch_rad)
	var cos_p: float = cos(pitch_rad)
	var dx: float = world_vs.x - camera_center_vs.x
	var dy: float = world_vs.y - camera_center_vs.y
	var rx: float = dx * cos_y - dy * sin_y
	var ry: float = dx * sin_y + dy * cos_y
	var sy: float = ry * squash_y - world_vs.z * cos_p
	return Vector2(rx, sy) * maxf(0.001, pixel_scale)


func _art_px_to_world_xy_at_z(art_px: Vector2, z: float, cos_y: float, sin_y: float, squash_y: float, cos_p: float) -> Vector2:
	var ry: float = (art_px.y + z * cos_p) / maxf(0.15, squash_y)
	return Vector2(
		camera_center_vs.x + (art_px.x * cos_y + ry * sin_y),
		camera_center_vs.y + (-art_px.x * sin_y + ry * cos_y)
	)


## Inverse top-down raymarch with binary bisection matching `voxel_terrain_canvas2d.gdshader`.
func canvas_to_world_pos(canvas_pos: Vector2) -> Vector3:
	var yaw_rad: float = deg_to_rad(camera_yaw_deg)
	var pitch_rad: float = deg_to_rad(clampf(pitch_deg, 15.0, 80.0))
	var cos_y: float = cos(yaw_rad)
	var sin_y: float = sin(yaw_rad)
	var squash_y: float = sin(pitch_rad)
	var cos_p: float = cos(pitch_rad)
	var art_px: Vector2 = canvas_pos / maxf(0.001, pixel_scale)

	if not _loaded:
		var w0: Vector2 = _art_px_to_world_xy_at_z(art_px, 0.0, cos_y, sin_y, squash_y, cos_p)
		return Vector3(w0.x, w0.y, 0.0)

	var z_hi: float = maxf(_z_max_vox, _z_min_vox + 1.0)
	var z_lo: float = minf(_z_min_vox, z_hi - 1.0)
	var z_span: float = z_hi - z_lo
	var max_dz_xy: float = 0.5 * maxf(1.0, _cell_size) * maxf(0.15, squash_y) / maxf(0.1, cos_p)
	var eff_step_z: float = minf(maxf(0.5, voxel_step_z), max_dz_xy)
	var steps: int = clampi(int(ceil(z_span / eff_step_z)), 8, 511)
	var dz: float = z_span / float(steps)
	var z_prev: float = z_hi

	for i in range(steps + 1):
		var z_curr: float = z_hi - float(i) * dz
		var w_curr: Vector2 = _art_px_to_world_xy_at_z(art_px, z_curr, cos_y, sin_y, squash_y, cos_p)
		if _is_world_in_bounds(w_curr):
			var h_curr: float = sample_height(w_curr.x, w_curr.y)
			if h_curr >= z_curr:
				# Refine hit crossing with binary bisection (exact for both top surfaces and cliff walls).
				var lo: float = z_curr
				var hi: float = z_prev
				for _b in range(6):
					var mid: float = 0.5 * (lo + hi)
					var w_mid: Vector2 = _art_px_to_world_xy_at_z(art_px, mid, cos_y, sin_y, squash_y, cos_p)
					if _is_world_in_bounds(w_mid) and sample_height(w_mid.x, w_mid.y) >= mid:
						lo = mid
					else:
						hi = mid
				var hit_z: float = 0.5 * (lo + hi)
				var hit_w: Vector2 = _art_px_to_world_xy_at_z(art_px, hit_z, cos_y, sin_y, squash_y, cos_p)
				return Vector3(hit_w.x, hit_w.y, hit_z)
		z_prev = z_curr

	var fallback_z: float = _water_level_z if _water_level_z > NO_WATER_Z else 0.0
	var wf: Vector2 = _art_px_to_world_xy_at_z(art_px, fallback_z, cos_y, sin_y, squash_y, cos_p)
	return Vector3(wf.x, wf.y, fallback_z)


## March along the exact 360° camera sightline from `world_vs` toward the camera
## to detect foreground cliff occlusion blocking a unit of height `unit_height_vox`.
func compute_unit_occlusion(world_vs: Vector3, unit_height_vox: float = 12.0) -> Dictionary:
	if not _loaded:
		return {
			"occluded": false,
			"occluded_ratio": 0.0,
			"occluded_z_vox": 0.0,
			"blocker_height_vox": 0.0,
		}
	var yaw_rad: float = deg_to_rad(camera_yaw_deg)
	var pitch_rad: float = deg_to_rad(clampf(pitch_deg, 15.0, 80.0))
	var cos_p: float = cos(pitch_rad)
	var sin_p: float = sin(pitch_rad)
	var step_xy := Vector2(sin(yaw_rad) * cos_p, cos(yaw_rad) * cos_p)
	var step_z: float = sin_p
	var ds: float = maxf(2.0, _cell_size * 0.5)
	var max_steps: int = 24
	var origin_xy := Vector2(world_vs.x, world_vs.y)

	var max_block_h: float = 0.0
	var blocker_h: float = 0.0
	for i in range(1, max_steps + 1):
		var s: float = float(i) * ds
		var p_xy: Vector2 = origin_xy + step_xy * s
		if not _is_world_in_bounds(p_xy):
			break
		var ray_z: float = world_vs.z + step_z * s
		var h: float = sample_height(p_xy.x, p_xy.y)
		var block_h: float = h - ray_z
		if block_h > max_block_h:
			max_block_h = block_h
			blocker_h = h

	var occluded: bool = max_block_h > 0.5
	var occluded_z: float = max_block_h if occluded else 0.0
	var ratio: float = clampf(occluded_z / maxf(1.0, unit_height_vox), 0.0, 1.0)
	return {
		"occluded": occluded,
		"occluded_ratio": ratio,
		"occluded_z_vox": occluded_z,
		"blocker_height_vox": blocker_h if occluded else 0.0,
	}


## Return zero-VRAM shader binding dictionary shared with `SpriteStack2D` & `SpriteStackBatch2D`.
func get_terrain_shader_binding() -> Dictionary:
	var t_scale: float = get_global_transform().x.length() if is_inside_tree() else absf(scale.x)
	var t_ps: float = maxf(0.001, pixel_scale * maxf(0.001, t_scale))
	var preset: Dictionary = BIOME_PRESETS.get(_biome, BIOME_PRESETS["temperate"])
	return {
		"enabled": _loaded and _height_wet_tex != null,
		"heights_wet_tex": _height_wet_tex,
		"fow_tex": _fow_tex,
		"fow_enabled": _fow_enabled,
		"map_min_xy": Vector2(-_world_half_w, -_world_half_d),
		"map_size_xy": Vector2(float(maxi(1, _grid_w - 1)) * _cell_size, float(maxi(1, _grid_h - 1)) * _cell_size),
		"grid_dims": Vector2(float(_grid_w), float(_grid_h)),
		"cell_size_vox": _cell_size,
		"z_min_vox": _z_min_vox,
		"z_max_vox": _z_max_vox,
		"voxel_step_z": voxel_step_z,
		"water_level_z": _water_level_z,
		"cam_yaw_rad": deg_to_rad(camera_yaw_deg),
		"xray_enabled": unit_occlusion_enabled,
		"xray_color": Color(0.35, 0.78, 1.0, 1.0),
		"conforming_shadows": true,
		"terrain_pixel_scale": t_ps,
		"water_time_sec": _time_sec if animate_water else 0.0,
		"water_wave_amp": water_wave_amp,
		"water_enhanced": water_enhanced,
		"water_shallow_rgb": preset["water_shallow"],
		"air_time_sec": _air_time_sec,
		"wind_vec_xy": wind_vec_xy,
		"wind_gust_strength": wind_gust_strength,
		"wind_gust_freq": wind_gust_freq,
		"rotor_count": mini(_rotor_active_count, AIR_MAX_ROTORS),
		"rotor_pos_alt_str": _rotor_pos_alt_str.duplicate(),
		"rotor_rad_ge_ph": _rotor_rad_ge_ph.duplicate(),
		"blast_count": mini(_blast_waves.size(), AIR_MAX_BLASTS),
		"blast_pos_age_pow": _blast_pos_age_pow.duplicate(),
		"blast_spd_wid_dec": _blast_spd_wid_dec.duplicate(),
		"searchlight_count": mini(_searchlight_count, MAX_SEARCHLIGHTS),
		"searchlight_origin_cone": _searchlight_origin_cone.duplicate(),
		"searchlight_target_range": _searchlight_target_range.duplicate(),
		"searchlight_col_int": _searchlight_col_int.duplicate(),
		"vpl_light_steps": vpl_light_steps,
	}


## Project, align, and apply foreground cliff occlusion to a list of `SpriteStack2D` units.
## Each entry expects `{"node": Node2D, "world_pos": Vector3}` (or `"world_xy": Vector2`)
## with optional `"unit_height_vox": float`.
func sync_sprite_stack_units(units: Array[Dictionary], per_pixel_terrain_binding: bool = true) -> Array[Dictionary]:
	var results: Array[Dictionary] = []
	var terrain_xform: Transform2D = get_global_transform() if is_inside_tree() else Transform2D.IDENTITY
	var binding: Dictionary = get_terrain_shader_binding() if per_pixel_terrain_binding else {}
	for entry in units:
		var node_v: Variant = entry.get("node", null)
		if node_v == null or not (node_v is Node2D):
			continue
		var node := node_v as Node2D
		var wpos: Vector3
		if entry.has("world_pos") and entry["world_pos"] is Vector3:
			wpos = entry["world_pos"] as Vector3
		elif entry.has("world_xy") and entry["world_xy"] is Vector2:
			var wxy: Vector2 = entry["world_xy"] as Vector2
			var wz: float = sample_height(wxy.x, wxy.y)
			if _water_level_z > NO_WATER_Z and is_flooded(wxy.x, wxy.y):
				wz = _water_level_z
			if bool(entry.get("use_pose_alt", false)) and node.has_method("get_composed_pose"):
				var pose_d: Variant = node.call("get_composed_pose")
				if pose_d is Dictionary:
					wz += maxf(0.0, float((pose_d as Dictionary).get("alt_vox", 0.0)))
			wpos = Vector3(wxy.x, wxy.y, wz)
		else:
			wpos = Vector3.ZERO

		var unit_h: float = float(entry.get("unit_height_vox", 12.0))
		var cpos: Vector2 = world_to_canvas_pos(wpos)
		if is_inside_tree():
			node.global_position = terrain_xform * cpos
		else:
			node.position = cpos

		node.set("yaw_deg", camera_yaw_deg)
		node.set("pitch_deg", pitch_deg)
		node.set("sun_az_deg", sun_az_deg)
		node.set("sun_elev_deg", sun_elev_deg)
		node.set("pixel_scale", pixel_scale)

		var occ: Dictionary = compute_unit_occlusion(wpos, unit_h) if unit_occlusion_enabled else {
			"occluded": false,
			"occluded_ratio": 0.0,
			"occluded_z_vox": 0.0,
			"blocker_height_vox": 0.0,
		}
		node.set("terrain_occlusion_alpha", unit_occlusion_alpha)
		node.set("terrain_occlude_z_vox", float(occ["occluded_z_vox"]))
		if per_pixel_terrain_binding:
			if node.has_method("set_terrain_binding"):
				node.call("set_terrain_binding", binding)
			if node.has_method("set_unit_world_pos"):
				node.call("set_unit_world_pos", wpos)

		results.append({
			"node": node,
			"world_pos": wpos,
			"canvas_pos": cpos,
			"occluded": bool(occ["occluded"]),
			"occluded_ratio": float(occ["occluded_ratio"]),
			"occluded_z_vox": float(occ["occluded_z_vox"]),
			"blocker_height_vox": float(occ["blocker_height_vox"]),
		})
	return results


## Broadcast terrain binding, unified point lights, camera/sun state, unit sync,
## and `MultiMesh` swarm instance updates to a `SpriteStackBatch2D` node.
func sync_batch_2d(batch: Node2D, units: Array = [], swarm_specs: Dictionary = {}) -> Dictionary:
	if batch == null or not is_instance_valid(batch):
		return {"ok": false, "error": "invalid batch", "units": []}
	var binding: Dictionary = get_terrain_shader_binding()
	var terrain_xform: Transform2D = get_global_transform() if is_inside_tree() else Transform2D.IDENTITY

	if batch.has_method("set_terrain_binding"):
		batch.call("set_terrain_binding", binding)
	sync_point_lights_to_batch(batch)
	sync_searchlights_to_batch(batch)
	if batch.has_method("set_vpl_light_steps"):
		batch.call("set_vpl_light_steps", vpl_light_steps)
	if batch.has_method("update_swarm_camera_and_sun"):
		batch.call(
			"update_swarm_camera_and_sun",
			camera_yaw_deg,
			pitch_deg,
			sun_az_deg,
			sun_elev_deg,
			pixel_scale,
			_z_min_vox,
			_z_max_vox
		)

	var typed_units: Array[Dictionary] = []
	for u in units:
		if u is Dictionary:
			typed_units.append(u as Dictionary)
	var unit_results: Array[Dictionary] = sync_sprite_stack_units(typed_units, true)
	var fow_on: bool = bool(binding.get("fow_enabled", false))
	for ur in unit_results:
		var unode: Node2D = ur.get("node", null) as Node2D
		if unode == null or not is_instance_valid(unode):
			continue
		if not fow_on:
			unode.visible = true
		else:
			var is_static: bool = bool(unode.get("fow_visible_in_explored"))
			var wpos: Vector3 = ur["world_pos"]
			var fstate: int = get_fow_state(Vector2(wpos.x, wpos.y))
			unode.visible = fstate >= (1 if is_static else 2)

	var swarm_counts: Dictionary = {}
	if batch.has_method("set_swarm_instances"):
		for sk_v in swarm_specs.keys():
			var sk: String = str(sk_v)
			var raw_list: Variant = swarm_specs[sk_v]
			if not (raw_list is Array):
				continue
			var inst_out: Array = []
			for raw_item in (raw_list as Array):
				var wpos := Vector3.ZERO
				var item_dict: Dictionary = {}
				var flags: int = 0
				if raw_item is Vector3:
					wpos = raw_item as Vector3
				elif raw_item is Vector2:
					var wxy: Vector2 = raw_item as Vector2
					var wz: float = sample_height(wxy.x, wxy.y)
					if _water_level_z > NO_WATER_Z and is_flooded(wxy.x, wxy.y):
						wz = _water_level_z
					wpos = Vector3(wxy.x, wxy.y, wz)
				elif raw_item is Dictionary:
					var d: Dictionary = raw_item as Dictionary
					item_dict = d.duplicate()
					if d.has("world_pos") and d["world_pos"] is Vector3:
						wpos = d["world_pos"] as Vector3
					elif d.has("world_xy") and d["world_xy"] is Vector2:
						var wxy: Vector2 = d["world_xy"] as Vector2
						var wz: float = sample_height(wxy.x, wxy.y)
						if _water_level_z > NO_WATER_Z and is_flooded(wxy.x, wxy.y):
							wz = _water_level_z
						wpos = Vector3(wxy.x, wxy.y, wz)
					flags = int(d.get("flags", 0))
					if d.has("xray_enabled"):
						flags = (flags | 1) if bool(d["xray_enabled"]) else (flags & ~1)
					if d.has("fow_visible_in_explored"):
						flags = (flags | 2) if bool(d["fow_visible_in_explored"]) else (flags & ~2)
				else:
					continue
				var cpos: Vector2 = terrain_xform * world_to_canvas_pos(wpos)
				item_dict["pos"] = cpos
				if not item_dict.has("pixel_scale"):
					item_dict["pixel_scale"] = pixel_scale
				item_dict["custom_data"] = Color(wpos.x, wpos.y, wpos.z, float(flags))
				inst_out.append(item_dict)
			batch.call("set_swarm_instances", sk, inst_out)
			swarm_counts[sk] = inst_out.size()

	return {
		"ok": true,
		"units": unit_results,
		"swarm_counts": swarm_counts,
	}


static func _is_finite_num(v: Variant) -> bool:
	var t: int = typeof(v)
	if t != TYPE_INT and t != TYPE_FLOAT:
		return false
	return is_finite(float(v))


static func _is_safe_unit_name(s: String) -> bool:
	if s.is_empty() or s.length() > 64:
		return false
	for i in range(s.length()):
		var c: int = s.unicode_at(i)
		var ok: bool = (
			(c >= 48 and c <= 57)
			or (c >= 65 and c <= 90)
			or (c >= 97 and c <= 122)
			or c == 95
			or c == 45
		)
		if not ok:
			return false
	return true


static func _is_safe_map_path(mp: String) -> bool:
	for i in range(mp.length()):
		var c: int = mp.unicode_at(i)
		if c == 0 or c == 92:
			return false
	if mp.contains(".."):
		return false
	return true


## Export deterministic `vst2d/1` scene state as a JSON-serializable Dictionary.
func export_scene_state_dict(units_meta: Array[Dictionary] = []) -> Dictionary:
	var norm_units: Array[Dictionary] = []
	for entry in units_meta:
		var u_name: String = str(entry.get("name", ""))
		var wx: float = 0.0
		var wy: float = 0.0
		var wxy_v: Variant = entry.get("world_xy", null)
		if wxy_v is Vector2:
			var wv: Vector2 = wxy_v as Vector2
			wx = wv.x
			wy = wv.y
		elif wxy_v is Array and (wxy_v as Array).size() >= 2:
			var wa: Array = wxy_v as Array
			wx = float(wa[0])
			wy = float(wa[1])
		elif entry.has("world_pos") and entry["world_pos"] is Vector3:
			var wp: Vector3 = entry["world_pos"] as Vector3
			wx = wp.x
			wy = wp.y
		var u_h: float = float(entry.get("unit_height_vox", 12.0))
		norm_units.append({
			"name": u_name,
			"world_xy": [wx, wy],
			"unit_height_vox": u_h,
		})

	var out: Dictionary = {
		"schema": VST2D_SCHEMA,
		"map_path": _source_map_path,
		"biome": _biome,
		"camera": {
			"center_vs": [camera_center_vs.x, camera_center_vs.y],
			"yaw_deg": camera_yaw_deg,
			"pitch_deg": pitch_deg,
			"pixel_scale": pixel_scale,
		},
		"voxel": {
			"snap_xy": voxel_snap_xy,
			"step_z": voxel_step_z,
		},
		"lighting": {
			"sun_az_deg": sun_az_deg,
			"sun_elev_deg": sun_elev_deg,
			"shadow_strength": shadow_strength,
			"shading_bands": shading_bands,
			"hue_shift_strength": hue_shift_strength,
			"animate_water": animate_water,
		},
		"occlusion": {
			"enabled": unit_occlusion_enabled,
			"alpha": unit_occlusion_alpha,
		},
		"craters": _crater_log.duplicate(true),
		"units": norm_units,
	}
	if not _point_lights.is_empty():
		out["point_lights"] = _point_lights.duplicate(true)
	if not _searchlights.is_empty():
		out["searchlights"] = get_searchlights()
	if vpl_light_steps != 0:
		(out["lighting"] as Dictionary)["vpl_light_steps"] = vpl_light_steps
	if _fow_enabled or not _tactical_rings.is_empty():
		out["tactical"] = {
			"fow_enabled": _fow_enabled,
			"rings": _tactical_rings.duplicate(true),
		}
	if not _is_water_default():
		out["water"] = {
			"enhanced": water_enhanced,
			"layers_mask": water_layers_mask,
			"quantize_levels": water_quantize_levels,
			"caustics_strength": caustics_strength,
			"ripple_strength": ripple_strength,
			"shore_foam_rings": shore_foam_rings,
			"bed_refraction_strength": bed_refraction_strength,
			"wave_amp": water_wave_amp,
			"trail_budget": wake_trail_budget,
		}
	if not _is_foliage_default():
		out["foliage"] = {
			"grass_enhanced": grass_enhanced,
			"grass_density": grass_density,
			"grass_blade_height_px": grass_blade_height_px,
			"grass_bend_gain": grass_bend_gain,
			"wind_vec_xy": [wind_vec_xy.x, wind_vec_xy.y],
			"wind_gust_strength": wind_gust_strength,
			"wind_gust_freq": wind_gust_freq,
		}
	return out


## Atomically validate and apply a `vst2d/1` scene state Dictionary.
func import_scene_state_dict(state: Dictionary, reload_map_if_needed: bool = true, base_dir: String = "") -> Dictionary:
	# --- Phase 1: Atomic Pre-Validation (zero mutations before all checks pass) ---
	if typeof(state.get("schema", null)) != TYPE_STRING or str(state.get("schema", "")) != VST2D_SCHEMA:
		return {"ok": false, "error": "Unsupported state schema: %s" % str(state.get("schema", ""))}

	var map_path_val: String = ""
	if state.has("map_path"):
		var mp_v: Variant = state["map_path"]
		if typeof(mp_v) != TYPE_STRING:
			return {"ok": false, "error": "map_path must be a string"}
		map_path_val = mp_v as String
		if not _is_safe_map_path(map_path_val):
			return {"ok": false, "error": "Unsafe map_path rejected"}

	var has_biome: bool = false
	var biome_val: String = _biome
	if state.has("biome"):
		var b_v: Variant = state["biome"]
		if typeof(b_v) != TYPE_STRING:
			return {"ok": false, "error": "biome must be a string"}
		biome_val = (b_v as String).to_lower()
		if not BIOME_PRESETS.has(biome_val):
			return {"ok": false, "error": "Unknown biome preset: %s" % biome_val}
		has_biome = true

	var has_cam_center: bool = false
	var cam_center_val: Vector2 = camera_center_vs
	var has_cam_yaw: bool = false
	var cam_yaw_val: float = camera_yaw_deg
	var has_cam_pitch: bool = false
	var cam_pitch_val: float = pitch_deg
	var has_cam_pixel_scale: bool = false
	var cam_pixel_scale_val: float = pixel_scale
	if state.has("camera"):
		var cam_v: Variant = state["camera"]
		if typeof(cam_v) != TYPE_DICTIONARY:
			return {"ok": false, "error": "camera must be a dictionary"}
		var cd: Dictionary = cam_v as Dictionary
		if cd.has("center_vs"):
			var cv_v: Variant = cd["center_vs"]
			if typeof(cv_v) != TYPE_ARRAY or (cv_v as Array).size() != 2:
				return {"ok": false, "error": "camera.center_vs must be a 2-element array"}
			var cva: Array = cv_v as Array
			if not _is_finite_num(cva[0]) or not _is_finite_num(cva[1]):
				return {"ok": false, "error": "camera.center_vs entries must be finite numbers"}
			has_cam_center = true
			cam_center_val = Vector2(float(cva[0]), float(cva[1]))
		if cd.has("yaw_deg"):
			var y_v: Variant = cd["yaw_deg"]
			if not _is_finite_num(y_v):
				return {"ok": false, "error": "camera.yaw_deg must be a finite number"}
			has_cam_yaw = true
			cam_yaw_val = float(y_v)
		if cd.has("pitch_deg"):
			var p_v: Variant = cd["pitch_deg"]
			if not _is_finite_num(p_v):
				return {"ok": false, "error": "camera.pitch_deg must be a finite number"}
			var pf: float = float(p_v)
			if pf < 15.0 or pf > 80.0:
				return {"ok": false, "error": "camera.pitch_deg out of range [15.0..80.0]"}
			has_cam_pitch = true
			cam_pitch_val = pf
		if cd.has("pixel_scale"):
			var ps_v: Variant = cd["pixel_scale"]
			if not _is_finite_num(ps_v):
				return {"ok": false, "error": "camera.pixel_scale must be a finite number"}
			var psf: float = float(ps_v)
			if psf < 1.0 or psf > 8.0:
				return {"ok": false, "error": "camera.pixel_scale out of range [1.0..8.0]"}
			has_cam_pixel_scale = true
			cam_pixel_scale_val = psf

	var has_vox_snap: bool = false
	var vox_snap_val: float = voxel_snap_xy
	var has_vox_step: bool = false
	var vox_step_val: float = voxel_step_z
	if state.has("voxel"):
		var vox_v: Variant = state["voxel"]
		if typeof(vox_v) != TYPE_DICTIONARY:
			return {"ok": false, "error": "voxel must be a dictionary"}
		var vd: Dictionary = vox_v as Dictionary
		if vd.has("snap_xy"):
			var sn_v: Variant = vd["snap_xy"]
			if not _is_finite_num(sn_v):
				return {"ok": false, "error": "voxel.snap_xy must be a finite number"}
			var snf: float = float(sn_v)
			if snf < 0.5 or snf > 8.0:
				return {"ok": false, "error": "voxel.snap_xy out of range [0.5..8.0]"}
			has_vox_snap = true
			vox_snap_val = snf
		if vd.has("step_z"):
			var st_v: Variant = vd["step_z"]
			if not _is_finite_num(st_v):
				return {"ok": false, "error": "voxel.step_z must be a finite number"}
			var stf: float = float(st_v)
			if stf < 0.5 or stf > 8.0:
				return {"ok": false, "error": "voxel.step_z out of range [0.5..8.0]"}
			has_vox_step = true
			vox_step_val = stf

	var has_lit_az: bool = false
	var lit_az_val: float = sun_az_deg
	var has_lit_elev: bool = false
	var lit_elev_val: float = sun_elev_deg
	var has_lit_shadow: bool = false
	var lit_shadow_val: float = shadow_strength
	var has_lit_bands: bool = false
	var lit_bands_val: int = shading_bands
	var has_lit_hue: bool = false
	var lit_hue_val: float = hue_shift_strength
	var has_lit_water: bool = false
	var lit_water_val: bool = animate_water
	var has_lit_vpl: bool = false
	var lit_vpl_val: int = DEFAULT_VPL_LIGHT_STEPS
	if state.has("lighting"):
		var lit_v: Variant = state["lighting"]
		if typeof(lit_v) != TYPE_DICTIONARY:
			return {"ok": false, "error": "lighting must be a dictionary"}
		var ld: Dictionary = lit_v as Dictionary
		if ld.has("sun_az_deg"):
			var az_v: Variant = ld["sun_az_deg"]
			if not _is_finite_num(az_v):
				return {"ok": false, "error": "lighting.sun_az_deg must be a finite number"}
			has_lit_az = true
			lit_az_val = float(az_v)
		if ld.has("sun_elev_deg"):
			var el_v: Variant = ld["sun_elev_deg"]
			if not _is_finite_num(el_v):
				return {"ok": false, "error": "lighting.sun_elev_deg must be a finite number"}
			var elf: float = float(el_v)
			if elf < 5.0 or elf > 89.0:
				return {"ok": false, "error": "lighting.sun_elev_deg out of range [5.0..89.0]"}
			has_lit_elev = true
			lit_elev_val = elf
		if ld.has("shadow_strength"):
			var sh_v: Variant = ld["shadow_strength"]
			if not _is_finite_num(sh_v):
				return {"ok": false, "error": "lighting.shadow_strength must be a finite number"}
			var shf: float = float(sh_v)
			if shf < 0.0 or shf > 1.0:
				return {"ok": false, "error": "lighting.shadow_strength out of range [0.0..1.0]"}
			has_lit_shadow = true
			lit_shadow_val = shf
		if ld.has("shading_bands"):
			var sb_v: Variant = ld["shading_bands"]
			if not _is_finite_num(sb_v):
				return {"ok": false, "error": "lighting.shading_bands must be a finite number"}
			var sbf: float = float(sb_v)
			if floor(sbf) != sbf or sbf < 0.0 or sbf > 8.0:
				return {"ok": false, "error": "lighting.shading_bands must be an integer in [0..8]"}
			has_lit_bands = true
			lit_bands_val = int(sbf)
		if ld.has("hue_shift_strength"):
			var hs_v: Variant = ld["hue_shift_strength"]
			if not _is_finite_num(hs_v):
				return {"ok": false, "error": "lighting.hue_shift_strength must be a finite number"}
			var hsf: float = float(hs_v)
			if hsf < 0.0 or hsf > 1.0:
				return {"ok": false, "error": "lighting.hue_shift_strength out of range [0.0..1.0]"}
			has_lit_hue = true
			lit_hue_val = hsf
		if ld.has("animate_water"):
			var aw_v: Variant = ld["animate_water"]
			if typeof(aw_v) != TYPE_BOOL:
				return {"ok": false, "error": "lighting.animate_water must be a boolean"}
			has_lit_water = true
			lit_water_val = aw_v as bool
		if ld.has("vpl_light_steps"):
			var vpl_v: Variant = ld["vpl_light_steps"]
			if not _is_finite_num(vpl_v):
				return {"ok": false, "error": "lighting.vpl_light_steps must be an integer in [0..32]"}
			var vpl_f: float = float(vpl_v)
			if floor(vpl_f) != vpl_f or vpl_f < 0.0 or vpl_f > 32.0:
				return {"ok": false, "error": "lighting.vpl_light_steps must be an integer in [0..32]"}
			has_lit_vpl = true
			lit_vpl_val = int(vpl_f)

	var has_occ_enabled: bool = false
	var occ_enabled_val: bool = unit_occlusion_enabled
	var has_occ_alpha: bool = false
	var occ_alpha_val: float = unit_occlusion_alpha
	if state.has("occlusion"):
		var occ_v: Variant = state["occlusion"]
		if typeof(occ_v) != TYPE_DICTIONARY:
			return {"ok": false, "error": "occlusion must be a dictionary"}
		var od: Dictionary = occ_v as Dictionary
		if od.has("enabled"):
			var oe_v: Variant = od["enabled"]
			if typeof(oe_v) != TYPE_BOOL:
				return {"ok": false, "error": "occlusion.enabled must be a boolean"}
			has_occ_enabled = true
			occ_enabled_val = oe_v as bool
		if od.has("alpha"):
			var oa_v: Variant = od["alpha"]
			if not _is_finite_num(oa_v):
				return {"ok": false, "error": "occlusion.alpha must be a finite number"}
			var oaf: float = float(oa_v)
			if oaf < 0.0 or oaf > 1.0:
				return {"ok": false, "error": "occlusion.alpha out of range [0.0..1.0]"}
			has_occ_alpha = true
			occ_alpha_val = oaf

	# Copy craters into local array BEFORE mutating `_crater_log` (prevents self-aliasing wipe).
	var validated_craters: Array[Dictionary] = []
	if state.has("craters"):
		var cr_v: Variant = state["craters"]
		if typeof(cr_v) != TYPE_ARRAY:
			return {"ok": false, "error": "craters must be an array"}
		var cr_arr: Array = cr_v as Array
		if cr_arr.size() > MAX_CRATERS:
			return {"ok": false, "error": "craters exceeds max count (%d)" % MAX_CRATERS}
		for i in range(cr_arr.size()):
			var ce_v: Variant = cr_arr[i]
			if typeof(ce_v) != TYPE_DICTIONARY:
				return {"ok": false, "error": "craters[%d] must be a dictionary" % i}
			var ce: Dictionary = ce_v as Dictionary
			var cxy_v: Variant = ce.get("xy", null)
			if typeof(cxy_v) != TYPE_ARRAY or (cxy_v as Array).size() != 2:
				return {"ok": false, "error": "craters[%d].xy must be a 2-element array" % i}
			var cxy: Array = cxy_v as Array
			if not _is_finite_num(cxy[0]) or not _is_finite_num(cxy[1]):
				return {"ok": false, "error": "craters[%d].xy entries must be finite numbers" % i}
			var cx: float = float(cxy[0])
			var cy: float = float(cxy[1])
			if absf(cx) > MAX_WORLD_COORD or absf(cy) > MAX_WORLD_COORD:
				return {"ok": false, "error": "craters[%d].xy out of bounds [-8192..8192]" % i}
			var cr_rad_v: Variant = ce.get("radius_vox", null)
			if not _is_finite_num(cr_rad_v):
				return {"ok": false, "error": "craters[%d].radius_vox must be a finite number" % i}
			var cr_rad: float = float(cr_rad_v)
			if cr_rad <= 0.0 or cr_rad > MAX_CRATER_RADIUS_VOX:
				return {"ok": false, "error": "craters[%d].radius_vox out of range (0.0..512.0]" % i}
			var cr_dep_v: Variant = ce.get("depth_vox", null)
			if not _is_finite_num(cr_dep_v):
				return {"ok": false, "error": "craters[%d].depth_vox must be a finite number" % i}
			var cr_dep: float = float(cr_dep_v)
			if cr_dep <= 0.0 or cr_dep > MAX_CRATER_DEPTH_VOX:
				return {"ok": false, "error": "craters[%d].depth_vox out of range (0.0..256.0]" % i}
			var cr_rim: float = 1.5
			if ce.has("rim_vox"):
				var cr_rim_v: Variant = ce["rim_vox"]
				if not _is_finite_num(cr_rim_v):
					return {"ok": false, "error": "craters[%d].rim_vox must be a finite number" % i}
				cr_rim = float(cr_rim_v)
				if cr_rim < 0.0 or cr_rim > MAX_CRATER_RIM_VOX:
					return {"ok": false, "error": "craters[%d].rim_vox out of range [0.0..64.0]" % i}
			validated_craters.append({
				"xy": [cx, cy],
				"radius_vox": cr_rad,
				"depth_vox": cr_dep,
				"rim_vox": cr_rim,
			})

	var validated_units: Array[Dictionary] = []
	if state.has("units"):
		var un_v: Variant = state["units"]
		if typeof(un_v) != TYPE_ARRAY:
			return {"ok": false, "error": "units must be an array"}
		var un_arr: Array = un_v as Array
		if un_arr.size() > MAX_UNITS:
			return {"ok": false, "error": "units exceeds max count (%d)" % MAX_UNITS}
		for i in range(un_arr.size()):
			var ue_v: Variant = un_arr[i]
			if typeof(ue_v) != TYPE_DICTIONARY:
				return {"ok": false, "error": "units[%d] must be a dictionary" % i}
			var ue: Dictionary = ue_v as Dictionary
			var un_name_v: Variant = ue.get("name", null)
			if typeof(un_name_v) != TYPE_STRING or not _is_safe_unit_name(un_name_v as String):
				return {"ok": false, "error": "units[%d].name must match ^[A-Za-z0-9_-]{1,64}$" % i}
			var uwxy_v: Variant = ue.get("world_xy", null)
			if typeof(uwxy_v) != TYPE_ARRAY or (uwxy_v as Array).size() != 2:
				return {"ok": false, "error": "units[%d].world_xy must be a 2-element array" % i}
			var uwxy: Array = uwxy_v as Array
			if not _is_finite_num(uwxy[0]) or not _is_finite_num(uwxy[1]):
				return {"ok": false, "error": "units[%d].world_xy entries must be finite numbers" % i}
			var ux: float = float(uwxy[0])
			var uy: float = float(uwxy[1])
			if absf(ux) > MAX_WORLD_COORD or absf(uy) > MAX_WORLD_COORD:
				return {"ok": false, "error": "units[%d].world_xy out of bounds [-8192..8192]" % i}
			var uh: float = 12.0
			if ue.has("unit_height_vox"):
				var uh_v: Variant = ue["unit_height_vox"]
				if not _is_finite_num(uh_v):
					return {"ok": false, "error": "units[%d].unit_height_vox must be a finite number" % i}
				uh = float(uh_v)
				if uh < 1.0 or uh > 256.0:
					return {"ok": false, "error": "units[%d].unit_height_vox out of range [1.0..256.0]" % i}
			validated_units.append({
				"name": un_name_v as String,
				"world_xy": [ux, uy],
				"unit_height_vox": uh,
			})

	var validated_point_lights: Array = []
	if state.has("point_lights"):
		var pl_v: Variant = state["point_lights"]
		if typeof(pl_v) != TYPE_ARRAY:
			return {"ok": false, "error": "point_lights must be an array"}
		var pl_arr: Array = pl_v as Array
		if pl_arr.size() > MAX_POINT_LIGHTS:
			return {"ok": false, "error": "point_lights exceeds max count (%d)" % MAX_POINT_LIGHTS}
		for i in range(pl_arr.size()):
			var pl_check: Dictionary = _validate_point_light_entry(pl_arr[i], true)
			if not bool(pl_check["ok"]):
				return {"ok": false, "error": "point_lights[%d]: %s" % [i, str(pl_check["error"])]}
			validated_point_lights.append(pl_check["dict"])

	var validated_searchlights: Array = []
	if state.has("searchlights"):
		var sl_v: Variant = state["searchlights"]
		if typeof(sl_v) != TYPE_ARRAY:
			return {"ok": false, "error": "searchlights must be an array"}
		var sl_arr: Array = sl_v as Array
		if sl_arr.size() > MAX_SEARCHLIGHTS:
			return {"ok": false, "error": "searchlights exceeds max count (%d)" % MAX_SEARCHLIGHTS}
		for i in range(sl_arr.size()):
			var sl_check: Dictionary = _validate_searchlight_entry(sl_arr[i], i, true)
			if not bool(sl_check["ok"]):
				return {"ok": false, "error": "searchlights[%d]: %s" % [i, str(sl_check["error"])]}
			validated_searchlights.append(sl_check["dict"])

	var has_tactical: bool = false
	var tact_fow_val: bool = false
	var validated_rings: Array = []
	if state.has("tactical"):
		var tact_v: Variant = state["tactical"]
		if typeof(tact_v) != TYPE_DICTIONARY:
			return {"ok": false, "error": "tactical must be a dictionary"}
		var td: Dictionary = tact_v as Dictionary
		if td.has("fow_enabled"):
			if typeof(td["fow_enabled"]) != TYPE_BOOL:
				return {"ok": false, "error": "tactical.fow_enabled must be a boolean"}
			tact_fow_val = td["fow_enabled"] as bool
		if td.has("rings"):
			var rg_v: Variant = td["rings"]
			if typeof(rg_v) != TYPE_ARRAY:
				return {"ok": false, "error": "tactical.rings must be an array"}
			var rg_arr: Array = rg_v as Array
			if rg_arr.size() > MAX_TACTICAL_RINGS:
				return {"ok": false, "error": "tactical.rings exceeds max count (%d)" % MAX_TACTICAL_RINGS}
			for i in range(rg_arr.size()):
				var rg_check: Dictionary = _validate_tactical_ring_entry(rg_arr[i], true)
				if not bool(rg_check["ok"]):
					return {"ok": false, "error": "tactical.rings[%d]: %s" % [i, str(rg_check["error"])]}
				validated_rings.append(rg_check["dict"])
		has_tactical = true

	var has_water: bool = false
	var w_enhanced: bool = DEFAULT_WATER_ENHANCED
	var w_layers_mask: int = DEFAULT_WATER_LAYERS_MASK
	var w_quantize_levels: float = DEFAULT_WATER_QUANTIZE_LEVELS
	var w_caustics_strength: float = DEFAULT_CAUSTICS_STRENGTH
	var w_ripple_strength: float = DEFAULT_RIPPLE_STRENGTH
	var w_shore_foam_rings: float = DEFAULT_SHORE_FOAM_RINGS
	var w_bed_refraction_strength: float = DEFAULT_BED_REFRACTION_STRENGTH
	var w_wave_amp: float = DEFAULT_WATER_WAVE_AMP
	var w_trail_budget: int = DEFAULT_WAKE_TRAIL_BUDGET
	if state.has("water"):
		var wat_v: Variant = state["water"]
		if typeof(wat_v) != TYPE_DICTIONARY:
			return {"ok": false, "error": "water must be a dictionary"}
		var wd: Dictionary = wat_v as Dictionary
		for wk in wd.keys():
			if typeof(wk) != TYPE_STRING or not WATER_STATE_KEYS.has(wk as String):
				return {"ok": false, "error": "water contains unknown key: %s" % str(wk)}
		if wd.has("enhanced"):
			if typeof(wd["enhanced"]) != TYPE_BOOL:
				return {"ok": false, "error": "water.enhanced must be a boolean"}
			w_enhanced = wd["enhanced"] as bool
		if wd.has("layers_mask"):
			var lm_v: Variant = wd["layers_mask"]
			if not _is_finite_num(lm_v):
				return {"ok": false, "error": "water.layers_mask must be an integer in [0..63]"}
			var lmf: float = float(lm_v)
			if floor(lmf) != lmf or lmf < 0.0 or lmf > 63.0:
				return {"ok": false, "error": "water.layers_mask must be an integer in [0..63]"}
			w_layers_mask = int(lmf)
		if wd.has("quantize_levels"):
			var ql_v: Variant = wd["quantize_levels"]
			if not _is_finite_num(ql_v):
				return {"ok": false, "error": "water.quantize_levels must be a finite number"}
			var qlf: float = float(ql_v)
			if qlf < 0.0 or qlf > 16.0:
				return {"ok": false, "error": "water.quantize_levels out of range [0.0..16.0]"}
			w_quantize_levels = qlf
		if wd.has("caustics_strength"):
			var cs_v: Variant = wd["caustics_strength"]
			if not _is_finite_num(cs_v):
				return {"ok": false, "error": "water.caustics_strength must be a finite number"}
			var csf: float = float(cs_v)
			if csf < 0.0 or csf > 1.0:
				return {"ok": false, "error": "water.caustics_strength out of range [0.0..1.0]"}
			w_caustics_strength = csf
		if wd.has("ripple_strength"):
			var rs_v: Variant = wd["ripple_strength"]
			if not _is_finite_num(rs_v):
				return {"ok": false, "error": "water.ripple_strength must be a finite number"}
			var rsf: float = float(rs_v)
			if rsf < 0.0 or rsf > 1.0:
				return {"ok": false, "error": "water.ripple_strength out of range [0.0..1.0]"}
			w_ripple_strength = rsf
		if wd.has("shore_foam_rings"):
			var sf_v: Variant = wd["shore_foam_rings"]
			if not _is_finite_num(sf_v):
				return {"ok": false, "error": "water.shore_foam_rings must be a finite number"}
			var sff: float = float(sf_v)
			if sff < 0.0 or sff > 6.0:
				return {"ok": false, "error": "water.shore_foam_rings out of range [0.0..6.0]"}
			w_shore_foam_rings = sff
		if wd.has("bed_refraction_strength"):
			var br_v: Variant = wd["bed_refraction_strength"]
			if not _is_finite_num(br_v):
				return {"ok": false, "error": "water.bed_refraction_strength must be a finite number"}
			var brf: float = float(br_v)
			if brf < 0.0 or brf > 1.0:
				return {"ok": false, "error": "water.bed_refraction_strength out of range [0.0..1.0]"}
			w_bed_refraction_strength = brf
		if wd.has("wave_amp"):
			var wa_v: Variant = wd["wave_amp"]
			if not _is_finite_num(wa_v):
				return {"ok": false, "error": "water.wave_amp must be a finite number"}
			var waf: float = float(wa_v)
			if waf < 0.0 or waf > 3.0:
				return {"ok": false, "error": "water.wave_amp out of range [0.0..3.0]"}
			w_wave_amp = waf
		if wd.has("trail_budget"):
			var tb_v: Variant = wd["trail_budget"]
			if not _is_finite_num(tb_v):
				return {"ok": false, "error": "water.trail_budget must be an integer in [20..128]"}
			var tbf: float = float(tb_v)
			if floor(tbf) != tbf or tbf < 20.0 or tbf > 128.0:
				return {"ok": false, "error": "water.trail_budget must be an integer in [20..128]"}
			w_trail_budget = int(tbf)
		has_water = true

	var has_foliage: bool = false
	var f_grass_enhanced: bool = DEFAULT_GRASS_ENHANCED
	var f_grass_density: float = DEFAULT_GRASS_DENSITY
	var f_grass_blade_height_px: float = DEFAULT_GRASS_BLADE_HEIGHT_PX
	var f_grass_bend_gain: float = DEFAULT_GRASS_BEND_GAIN
	var f_wind_vec_xy: Vector2 = DEFAULT_WIND_VEC_XY
	var f_wind_gust_strength: float = DEFAULT_WIND_GUST_STRENGTH
	var f_wind_gust_freq: float = DEFAULT_WIND_GUST_FREQ
	if state.has("foliage"):
		var fol_v: Variant = state["foliage"]
		if typeof(fol_v) != TYPE_DICTIONARY:
			return {"ok": false, "error": "foliage must be a dictionary"}
		var fd: Dictionary = fol_v as Dictionary
		for fk in fd.keys():
			if typeof(fk) != TYPE_STRING or not FOLIAGE_STATE_KEYS.has(fk as String):
				return {"ok": false, "error": "foliage contains unknown key: %s" % str(fk)}
		if fd.has("grass_enhanced"):
			if typeof(fd["grass_enhanced"]) != TYPE_BOOL:
				return {"ok": false, "error": "foliage.grass_enhanced must be a boolean"}
			f_grass_enhanced = fd["grass_enhanced"] as bool
		if fd.has("grass_density"):
			var gd_v: Variant = fd["grass_density"]
			if not _is_finite_num(gd_v):
				return {"ok": false, "error": "foliage.grass_density must be a finite number"}
			var gdf: float = float(gd_v)
			if gdf < 0.0 or gdf > 1.0:
				return {"ok": false, "error": "foliage.grass_density out of range [0.0..1.0]"}
			f_grass_density = gdf
		if fd.has("grass_blade_height_px"):
			var gh_v: Variant = fd["grass_blade_height_px"]
			if not _is_finite_num(gh_v):
				return {"ok": false, "error": "foliage.grass_blade_height_px must be a finite number"}
			var ghf: float = float(gh_v)
			if ghf < 1.0 or ghf > 6.0:
				return {"ok": false, "error": "foliage.grass_blade_height_px out of range [1.0..6.0]"}
			f_grass_blade_height_px = ghf
		if fd.has("grass_bend_gain"):
			var gb_v: Variant = fd["grass_bend_gain"]
			if not _is_finite_num(gb_v):
				return {"ok": false, "error": "foliage.grass_bend_gain must be a finite number"}
			var gbf: float = float(gb_v)
			if gbf < 0.0 or gbf > 3.0:
				return {"ok": false, "error": "foliage.grass_bend_gain out of range [0.0..3.0]"}
			f_grass_bend_gain = gbf
		if fd.has("wind_vec_xy"):
			var wv_v: Variant = fd["wind_vec_xy"]
			if typeof(wv_v) != TYPE_ARRAY or (wv_v as Array).size() != 2:
				return {"ok": false, "error": "foliage.wind_vec_xy must be a 2-element numeric array"}
			var wva: Array = wv_v as Array
			if not _is_finite_num(wva[0]) or not _is_finite_num(wva[1]):
				return {"ok": false, "error": "foliage.wind_vec_xy entries must be finite numbers"}
			var wvx: float = float(wva[0])
			var wvy: float = float(wva[1])
			if wvx < -12.0 or wvx > 12.0 or wvy < -12.0 or wvy > 12.0:
				return {"ok": false, "error": "foliage.wind_vec_xy out of range [-12.0..12.0]"}
			f_wind_vec_xy = Vector2(wvx, wvy)
		if fd.has("wind_gust_strength"):
			var wg_v: Variant = fd["wind_gust_strength"]
			if not _is_finite_num(wg_v):
				return {"ok": false, "error": "foliage.wind_gust_strength must be a finite number"}
			var wgf: float = float(wg_v)
			if wgf < 0.0 or wgf > 3.0:
				return {"ok": false, "error": "foliage.wind_gust_strength out of range [0.0..3.0]"}
			f_wind_gust_strength = wgf
		if fd.has("wind_gust_freq"):
			var wf_v: Variant = fd["wind_gust_freq"]
			if not _is_finite_num(wf_v):
				return {"ok": false, "error": "foliage.wind_gust_freq must be a finite number"}
			var wff: float = float(wf_v)
			if wff < 0.05 or wff > 4.0:
				return {"ok": false, "error": "foliage.wind_gust_freq out of range [0.05..4.0]"}
			f_wind_gust_freq = wff
		has_foliage = true

	var resolved_map_path: String = ""
	if not map_path_val.is_empty():
		var is_abs: bool = (
			map_path_val.begins_with("res://")
			or map_path_val.begins_with("user://")
			or map_path_val.is_absolute_path()
		)
		if not is_abs and not base_dir.is_empty():
			resolved_map_path = base_dir.path_join(map_path_val)
		else:
			resolved_map_path = map_path_val

	var needs_map_reload: bool = (
		reload_map_if_needed
		and not resolved_map_path.is_empty()
		and (not _loaded or _source_map_path != resolved_map_path)
	)
	if not needs_map_reload and not _loaded and not validated_craters.is_empty():
		return {"ok": false, "error": "Cannot replay craters without a loaded map"}

	# --- Phase 2: Load map first (if needed) so state overrides take precedence ---
	var reloaded_map: bool = false
	if needs_map_reload:
		var load_res: Dictionary = load_vsmap(resolved_map_path)
		if not bool(load_res.get("ok", false)):
			return {"ok": false, "error": "Failed to load map: %s" % str(load_res.get("error", resolved_map_path))}
		reloaded_map = true

	# Otherwise restore clean baseline and rebuild GPU `_height_wet_buf` even if `craters` is empty.
	if not reloaded_map and _loaded and _base_heights.size() == _grid_w * _grid_h:
		_heights = _base_heights.duplicate()
		_wet_mask = _base_wet_mask.duplicate()
		var n: int = _grid_w * _grid_h
		if _height_wet_buf.size() != n * 2:
			_height_wet_buf.resize(n * 2)
		for i in range(n):
			_height_wet_buf[i * 2] = _heights[i]
			_height_wet_buf[i * 2 + 1] = float(_wet_mask[i])
		if _scorch_buf.size() != n:
			_scorch_buf.resize(n)
		_scorch_buf.fill(0)
		_z_min_vox = _base_z_min_vox
		_z_max_vox = _base_z_max_vox
		_crater_log.clear()
		_crater_count = 0
		clear_point_lights()
		clear_searchlights()
		clear_tactical_waves()
		vpl_light_steps = DEFAULT_VPL_LIGHT_STEPS
		set_fow_enabled(false)
		clear_tactical_rings()
		clear_water_wakes(true)
		clear_air_field()
		if _fow_buf.size() != n:
			_fow_buf.resize(n)
		_fow_buf.fill(0)
		if _tread_buf.size() != _tread_packed_w * _tread_h:
			_tread_buf.resize(_tread_packed_w * _tread_h)
		_tread_buf.fill(0)
		_fow_dirty = false
		_tread_dirty = false
		_tactical_dirty = false
		if _height_wet_img != null and _height_wet_tex != null:
			_height_wet_img.set_data(_grid_w, _grid_h, false, Image.FORMAT_RGF, _height_wet_buf.to_byte_array())
			_height_wet_tex.update(_height_wet_img)
		if _scorch_img != null and _scorch_tex != null:
			_scorch_img.set_data(_grid_w, _grid_h, false, Image.FORMAT_R8, _scorch_buf)
			_scorch_tex.update(_scorch_img)
		if _fow_img != null and _fow_tex != null:
			_fow_img.set_data(_grid_w, _grid_h, false, Image.FORMAT_R8, _fow_buf)
			_fow_tex.update(_fow_img)
		if _tread_img != null and _tread_tex != null and _tread_packed_w > 0 and _tread_h > 0:
			_tread_img.set_data(_tread_packed_w, _tread_h, false, Image.FORMAT_R8, _tread_buf)
			_tread_tex.update(_tread_img)
		_rebuild_pyramid_full()
		if _material != null:
			_material.set_shader_parameter("z_min_vox", _z_min_vox)
			_material.set_shader_parameter("z_max_vox", _z_max_vox)

	if not has_water:
		_reset_water_defaults()
	if not has_foliage:
		_reset_foliage_defaults()

	# --- Phase 3: Apply state overrides, sync uniforms, replay craters ---
	if has_biome:
		if biome_val != _biome:
			_biome_colors = {}
		_biome = biome_val
		_sync_biome_uniforms(_biome_colors)
	if has_cam_center:
		camera_center_vs = cam_center_val
	if has_cam_yaw:
		camera_yaw_deg = cam_yaw_val
	if has_cam_pitch:
		pitch_deg = cam_pitch_val
	if has_cam_pixel_scale:
		pixel_scale = cam_pixel_scale_val
	if has_vox_snap:
		voxel_snap_xy = vox_snap_val
	if has_vox_step:
		voxel_step_z = vox_step_val
	if has_lit_az:
		sun_az_deg = lit_az_val
	if has_lit_elev:
		sun_elev_deg = lit_elev_val
	if has_lit_shadow:
		shadow_strength = lit_shadow_val
	if has_lit_bands:
		shading_bands = lit_bands_val
	if has_lit_hue:
		hue_shift_strength = lit_hue_val
	if has_lit_water:
		animate_water = lit_water_val
	if has_lit_vpl:
		vpl_light_steps = lit_vpl_val
	elif not reloaded_map:
		vpl_light_steps = DEFAULT_VPL_LIGHT_STEPS
	if has_occ_enabled:
		unit_occlusion_enabled = occ_enabled_val
	if has_occ_alpha:
		unit_occlusion_alpha = occ_alpha_val

	if not validated_point_lights.is_empty():
		set_point_lights(validated_point_lights)
	elif not reloaded_map:
		clear_point_lights()

	if not validated_searchlights.is_empty():
		set_searchlights(validated_searchlights)
	elif not reloaded_map:
		clear_searchlights()

	if has_tactical:
		set_fow_enabled(tact_fow_val)
		set_tactical_rings(validated_rings)
	elif not reloaded_map:
		set_fow_enabled(false)
		clear_tactical_rings()

	if has_water:
		water_enhanced = w_enhanced
		water_layers_mask = w_layers_mask
		water_quantize_levels = w_quantize_levels
		caustics_strength = w_caustics_strength
		ripple_strength = w_ripple_strength
		shore_foam_rings = w_shore_foam_rings
		bed_refraction_strength = w_bed_refraction_strength
		water_wave_amp = w_wave_amp
		wake_trail_budget = w_trail_budget

	if has_foliage:
		grass_enhanced = f_grass_enhanced
		grass_density = f_grass_density
		grass_blade_height_px = f_grass_blade_height_px
		grass_bend_gain = f_grass_bend_gain
		wind_vec_xy = f_wind_vec_xy
		wind_gust_strength = f_wind_gust_strength
		wind_gust_freq = f_wind_gust_freq

	_sync_all_uniforms()
	_request_redraw()

	for c_entry in validated_craters:
		var cxy: Array = c_entry["xy"] as Array
		carve_crater(
			Vector2(float(cxy[0]), float(cxy[1])),
			float(c_entry["radius_vox"]),
			float(c_entry["depth_vox"]),
			float(c_entry["rim_vox"])
		)

	return {
		"ok": true,
		"biome": _biome,
		"map_path": _source_map_path,
		"crater_count": _crater_count,
		"units": validated_units,
		"reloaded_map": reloaded_map,
	}


## Save deterministic `vst2d/1` state JSON to disk.
func save_state_json(path: String, units_meta: Array[Dictionary] = []) -> Dictionary:
	if path.is_empty():
		return {"ok": false, "error": "Empty state path"}
	var state: Dictionary = export_scene_state_dict(units_meta)
	var json_txt: String = JSON.stringify(state, "\t")
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return {"ok": false, "error": "Failed to open state file for writing: %s" % path}
	f.store_string(json_txt)
	f.close()
	return {
		"ok": true,
		"path": path,
		"bytes": json_txt.to_utf8_buffer().size(),
		"crater_count": _crater_count,
	}


## Load deterministic `vst2d/1` state JSON from disk with pre-read size cap.
func load_state_json(path: String) -> Dictionary:
	if path.is_empty() or not FileAccess.file_exists(path):
		return {"ok": false, "error": "State file not found: %s" % path}
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return {"ok": false, "error": "Failed to open state file: %s" % path}
	var flen: int = f.get_length()
	if flen < 0 or flen > MAX_STATE_JSON_BYTES:
		f.close()
		return {"ok": false, "error": "State JSON exceeds max size (%d bytes)" % MAX_STATE_JSON_BYTES}
	var txt: String = f.get_as_text()
	f.close()
	var parsed: Variant = JSON.parse_string(txt)
	if not (parsed is Dictionary):
		return {"ok": false, "error": "Invalid JSON object in state file: %s" % path}
	return import_scene_state_dict(parsed as Dictionary, true, path.get_base_dir())


func get_telemetry() -> Dictionary:
	return {
		"draw_calls": 1,
		"child_count": get_child_count(),
		"vram_bytes": _vram_bytes + _wake_vram_bytes,
		"crater_count": _crater_count,
		"grid_w": _grid_w,
		"grid_h": _grid_h,
		"biome": _biome,
		"loaded": _loaded,
	}
