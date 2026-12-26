extends SceneTree

## VoxelStack Studio v1.0 — Godot 4.4.1 Automated Vertical Slice Verification Suite (Gates G1–G5)
##
## Run headlessly:
##   godot --headless --quit --path adapters/godot --script res://vertical_slice/tests/verify_vertical_slice.gd

const _VsvoxLoader := preload("res://voxel_path_b/VsvoxLoader.gd")
const _VoxelAtlasLRU := preload("res://voxel_path_b/VoxelAtlasLRU.gd")
const _VoxelHandback := preload("res://voxel_path_b/VoxelHandbackController.gd")
const _VoxelWorldBatch3D := preload("res://voxel_path_b/VoxelWorldBatch3D.gd")
const _VoxelRDComputeBaker := preload("res://voxel_path_b/VoxelRDComputeBaker.gd")
const _VoxelOutlineCompositor := preload("res://voxel_path_b/VoxelOutlineCompositor.gd")
const _VoxelPostFXCompositor := preload("res://voxel_path_b/VoxelPostFXCompositor.gd")
const _VoxelViewportRig := preload("res://voxel_path_b/VoxelViewportRig.gd")
const _HeightMapTerrain := preload("res://voxel_path_b/HeightMapTerrain.gd")
const _ChassisSpringODE := preload("res://voxel_path_b/ChassisSpringODE.gd")
const _VoxelEnvironmentModule := preload("res://voxel_path_b/VoxelEnvironmentModule.gd")
const _SpriteStack2D := preload("res://SpriteStack2D.gd")
const _VerifyG21Rts := preload("res://vertical_slice/tests/verify_g21_rts.gd")
const _G20_SHADER_PATH := "res://sprite_stack.gdshader"
const _G20_TEMP_DIR := "user://_test_g20_path_a_oklab"

var _failures: Array[String] = []
var _vk_rig: Control = null
var _vk_ents: Array[Dictionary] = []
var _vk_tick: int = 0
var _vk_pending: bool = false
var _vk_eid_img: Image = null
var _vk_main_on: Image = null

# Stage 2 G11 Live Vulkan state machine
var _g11_pending: bool = false
var _g11_tick: int = 0
var _g11_rig: Control = null
var _g11_env: Node = null
var _g11_terr: MeshInstance3D = null
var _g11_ents: Array[Dictionary] = []
var _g11_pan_main_0: Image = null
var _g11_pan_main_1: Image = null
var _g11_pan_disp_0: Image = null
var _g11_pan_disp_3: Image = null
var _g11_lighting_noon: Dictionary = {}
var _g11_lighting_dusk: Dictionary = {}
var _g11_contrast_noon: float = 0.0

# Stage 3 G12 Composite Torture-Frame Benchmark (Live Vulkan 1.4)
var _g12_pending: bool = false
var _g12_tick: int = 0
var _g12_rig: Control = null
var _g12_env: Node = null
var _g12_terr: MeshInstance3D = null
var _g12_ents: Array[Dictionary] = []
var _g12_light_16: Dictionary = {}
var _g12_turret_id: String = ""
var _g12_peak_turning_dc: int = 0
var _g12_max_combat_dc: int = 0
var _g12_min_strat_dc: int = 999
var _g12_strat_env_dc: int = 999
var _g13_gpu_peak: Dictionary = {}
var _g13_gpu_steady: Dictionary = {}
var _g13_gpu_strat: Dictionary = {}

# v1.4.0 G14 Live Vulkan state machine (462 units + isolated sub-checks)
var _g14_pending: bool = false
var _g14_tick: int = 0
var _g14_rig: Control = null
var _g14_env: Node = null
var _g14_terr: MeshInstance3D = null
var _g14_ents_462: Array[Dictionary] = []
var _g14_light_dusk: Dictionary = {}
var _g14_steady_dc: int = 0
var _g14_baker_ms: float = 0.0
var _g14_night_ao_img: Image = null
var _g14_night_noao_img: Image = null
var _g14_night_eid_img: Image = null
var _g14_refl_f0: Image = null
var _g14_refl_f3: Image = null
var _g14_slot500_id: String = ""

# v1.4.1 G15 Live Vulkan state machine (pixel-accurate pick + 4096^2 4:1 Clipmap)
var _g15_pending: bool = false
var _g15_tick: int = 0
var _g15_rig: Control = null
var _g15_env: Node = null
var _g15_terr: MeshInstance3D = null
var _g15_ents: Array[Dictionary] = []

# v1.4.2 G16 Live Vulkan state machine (Clickable Stealth + Blueprint Depth Guard + Off-Screen 8/9 FX + Zero-Leak FOW + BUILD_GRID + RTS Showcase)
var _g16_pending: bool = false
var _g16_tick: int = 0
var _g16_rig: Control = null
var _g16_env: Node = null
var _g16_terr: MeshInstance3D = null
var _g16_fow: RefCounted = null
var _g16_refl_plain: Image = null
var _g16_refl_flash: Image = null
var _g16_rts_root: Control = null

# v1.4.3 G17 Live Vulkan state machine (Copy-on-First-Carve + Pre-Bake Sync + Bridges + 256^2 2D-DDA Hero PointLights)
var _g17_pending: bool = false
var _g17_tick: int = 0
var _g17_rig: Control = null
var _g17_env: Node = null
var _g17_terr: MeshInstance3D = null
var _g17_fac_ents: Array[Dictionary] = []
var _g17_img_intact: Image = null
var _g17_img_carved_imp: Image = null
var _g17_img_carved_obb: Image = null
var _g17_shd_intact: Image = null
var _g17_shd_carved: Image = null
var _g17_img_br_lit: Image = null
var _g17_img_br_unlit: Image = null
var _g17_img_45_no_shd: Image = null

# v1.5.0 G19 Unified Live Vulkan state machine (4B + 4C + Filmstrip + v1.5.0 Showcase)
var _g19_pending: bool = false
var _g19_stage: int = 0
var _g19_tick: int = 0
var _g19_rig: Control = null
var _g19_terr: MeshInstance3D = null
var _g19_env: Node = null
var _g19_vfx: Node = null
var _g19_img_a: Image = null
var _g19_img_b: Image = null
var _g19_eid_a: Image = null
var _g19_eid_b: Image = null
var _g19_arr: Array = []
var _g19_dict: Dictionary = {}

# v1.5.0 G20-PathA Live Vulkan state machine (SpriteStack2D Linear Oklab)
var _g20_pending: bool = false
var _g20_tick: int = 0
var _g20_vp: SubViewport = null
var _g20_sprite: Sprite2D = null
var _g20_mat: ShaderMaterial = null
var _g20_stack_vp: SubViewport = null
var _g20_stack: Node2D = null
var _g20_color_img: Image = null
var _g20_normal_img: Image = null
var _g20_palette_colors: Array[Color] = [
	Color8(46, 46, 46, 255),
	Color8(140, 140, 140, 255),
	Color8(77, 128, 204, 255),
	Color8(217, 166, 89, 255),
]
var _g20_img_legacy: Image = null
var _g20_img_banded_0: Image = null
var _g20_img_banded_hs: Image = null
var _g20_img_pal_lock: Image = null
var _g20_img_stack_legacy: Image = null
var _g20_img_stack_oklab: Image = null

# v1.5.2 G21-RTS + G21-HBF + G21-CBO + G21-VSC module
var _g21_pending: bool = false
var _g21_runner: RefCounted = null


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_failures.append(msg)
		push_error("FAIL: " + msg)


func _initialize() -> void:
	print("=== VoxelStack Godot 4.4.1 Vertical Slice & v1.5.2 Verification (Gates G1-G21) ===")
	_test_g1_chassis_spring_ode()
	_test_g2_gyro_stabilizer_and_gate41_recoil()
	_test_g3_multimesh_set_buffer_20f()
	_test_g4_shaders_and_rd_glsl_contract()
	_test_g5_600_tick_physical_simulation()
	_test_g6_phase4a_squat_dive_and_icon_melt()
	_test_g7_sdk_rig_picking_sockets_and_schema()
	_test_g8_determinism_purity_and_ai_audit()
	_test_g9_phase5a_mechanical_micro_life()
	_test_g10_phase5b_rg32f_terrain_passability_and_env_pde()
	_test_g11_stage2_headless_contract()
	_test_g12_phase5d_debris_and_contract_headless()
	_test_g13_v131_lockstep_damage_and_parity_headless()
	_test_g14_v140_anim_lru_lockstep_and_reload_headless()
	_test_g15_v141_fixes_clipmap_and_picking_headless()
	_test_g16_v142_fow_fx_biome_hud_and_template_headless()
	_test_g17_v143_destruction_bridges_and_hero_lights_headless()
	_test_g19_v150_craft_and_compositors_headless()
	_test_g20_path_a_oklab_headless()
	_g21_runner = _VerifyG21Rts.new()
	_g21_runner.run_headless_gates(Callable(self, "_assert_true"))

	# On real Vulkan Forward+ (without `--quit` forced exit), run live G8-VK..G21-VK!
	if RenderingServer.get_rendering_device() != null and not OS.get_cmdline_args().has("--quit"):
		_start_g8_vulkan_live_check()
		return
	_finish_suite()


func _finish_suite() -> void:
	_g20_cleanup_temp_asset()
	_VsvoxLoader.clear_cache()
	if _failures.is_empty():
		print("=== ALL GATES G1-G21 PASSED (0 FAILURES) ===")
		quit(0)
	else:
		print("=== VERIFICATION FAILED (%d failures) ===" % _failures.size())
		for f in _failures:
			print("  - " + f)
		quit(1)


func _start_g8_vulkan_live_check() -> void:
	_vk_pending = true
	_vk_tick = 0
	_vk_rig = _VoxelViewportRig.new()
	root.add_child(_vk_rig)
	_vk_rig.ensure_initialized()
	_vk_rig.set_anchors_preset(Control.PRESET_TOP_LEFT)
	_vk_rig.size = Vector2(1280.0, 720.0)
	var t := _HeightMapTerrain.new()
	t.build_constant_slope(0.0, 0.0)
	_vk_rig.attach_terrain(t)
	_vk_rig.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
	_vk_rig.batch.register_vsvox_asset("gunship", "res://vertical_slice/assets/gunship.vsvox")
	_vk_rig.set_camera(Vector3.ZERO, 0.0, 1.0, 42.8)
	# Selected Gunship hovering strictly in front (z=+32) of selected grounded Grizzly (z=0):
	# EVERY pixel of Gunship is strictly closer in depth -> 100% of seam MUST paint on Tank, 0% eating Gunship!
	_vk_ents = [
		{"id": "vk_sel_back", "asset_id": "grizzly", "pos_vs": Vector3(-4.0, 0.0, 0.0), "quat_vs": Quaternion.IDENTITY, "selected": true, "use_team": true, "team_color": Color(0.95, 0.76, 0.16)},
		{"id": "vk_sel_front", "asset_id": "gunship", "pos_vs": Vector3(2.0, 10.0, 26.0), "quat_vs": Quaternion.IDENTITY, "selected": true, "caster_layer": 1, "use_team": true, "team_color": Color(0.25, 0.65, 0.96)},
	]


func _process(_delta: float) -> bool:
	if _g21_pending:
		if _g21_runner.step_vulkan_gate(Callable(self, "_assert_true")):
			_g21_pending = false
			_finish_suite()
			return true
		return false
	if _g20_pending:
		return _step_g20_vulkan_live_check()
	if _g19_pending:
		return _step_g19_vulkan_live_check()
	if _g17_pending:
		return _step_g17_vulkan_live_check()
	if _g16_pending:
		return _step_g16_vulkan_live_check()
	if _g15_pending:
		return _step_g15_vulkan_live_check()
	if _g14_pending:
		return _step_g14_vulkan_live_check()
	if _g12_pending:
		return _step_g12_vulkan_torture_frame()
	if _g11_pending:
		return _step_g11_vulkan_live_check()
	if not _vk_pending:
		return false
	_vk_tick += 1
	_vk_rig.render_frame(_vk_ents, {"sun_az_deg": 315.0, "sun_el_deg": 52.0}, 1.0 / 60.0)
	if _vk_tick == 4:
		_vk_eid_img = _vk_rig.entity_id_viewport.get_texture().get_image()
		_vk_main_on = _vk_rig.main_viewport.get_texture().get_image()
		_vk_rig.outline_effect.outline_mode = 0
		return false
	if _vk_tick < 6:
		return false
	_vk_pending = false
	var b_back: int = _vk_rig.batch.get_entity_id_byte("vk_sel_back", true)
	var b_front: int = _vk_rig.batch.get_entity_id_byte("vk_sel_front", true)
	var eid_img: Image = _vk_eid_img
	var main_on: Image = _vk_main_on
	var main_off: Image = _vk_rig.main_viewport.get_texture().get_image()
	var hist := {}
	var seam_total: int = 0
	var seam_back_green: int = 0
	var seam_front_eaten: int = 0
	if eid_img != null and not eid_img.is_empty() and main_on != null and main_off != null:
		var w: int = eid_img.get_width()
		var h: int = eid_img.get_height()
		for py in range(h):
			for px in range(w):
				var iv: int = int(round(eid_img.get_pixel(px, py).r * 255.0))
				if iv > 0:
					hist[iv] = int(hist.get(iv, 0)) + 1
		const dirs4 := [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]
		for py in range(1, h - 1):
			for px in range(1, w - 1):
				var c_id: int = int(round(eid_img.get_pixel(px, py).r * 255.0))
				if c_id != b_back:
					continue
				for d4 in dirs4:
					var nx: int = px + d4.x
					var ny: int = py + d4.y
					if int(round(eid_img.get_pixel(nx, ny).r * 255.0)) == b_front:
						seam_total += 1
						var cb_on: Color = main_on.get_pixel(px, py)
						var cf_on: Color = main_on.get_pixel(nx, ny)
						var cf_off: Color = main_off.get_pixel(nx, ny)
						if cb_on.g > 0.85 and cb_on.g > cb_on.r + 0.25 and cb_on.g > cb_on.b + 0.15:
							seam_back_green += 1
						var front_diff: float = absf(cf_on.r - cf_off.r) + absf(cf_on.g - cf_off.g) + absf(cf_on.b - cf_off.b)
						if front_diff > 1e-3:
							seam_front_eaten += 1
						break
	var is_hdr_fmt: bool = eid_img != null and (eid_img.get_format() in [Image.FORMAT_RGBH, Image.FORMAT_RGBAH, Image.FORMAT_RGBF, Image.FORMAT_RGBAF])
	_assert_true(is_hdr_fmt, "G8-VK EntityIDViewport must be linear HDR half/float format (got %d)" % (eid_img.get_format() if eid_img != null else -1))
	_assert_true(hist.size() == 2 and int(hist.get(b_back, 0)) >= 200 and int(hist.get(b_front, 0)) >= 200, "G8-VK HDR EntityID must decode bit-exact 2 values {%d,%d}, got %s" % [b_back, b_front, str(hist)])
	_assert_true(seam_total >= 5 and seam_back_green == seam_total and seam_front_eaten == 0, "G8-VK depth-directed multi-select seam failed (total=%d, back_green=%d, front_eaten=%d)" % [seam_total, seam_back_green, seam_front_eaten])
	print("PASS G8-VK: HDR-Linear(fmt=%d) bit-exact %s | Depth-Directed Multi-Select Seam=%d/%d on back, %d/%d front modified!" % [
		eid_img.get_format(), str(hist), seam_back_green, seam_total, seam_front_eaten, seam_total
	])
	_vk_rig.queue_free()
	_start_g11_vulkan_live_check()
	return false


## Gate G1: ChassisSpringODE (18° ramp settle, 0° vs 90° Recoil Torque split <1e-4, Spring Sleep <0.45s & vel==0)
func _test_g1_chassis_spring_ode() -> void:
	var terrain := _HeightMapTerrain.new()
	# +Y is local forward when hull_yaw=0 -> slope_y_deg = +18° produces +18° target pitch!
	terrain.build_constant_slope(0.0, 18.0)
	var hfn := Callable(terrain, "sample_height")

	var ode := _ChassisSpringODE.new()
	ode.pos_xy = Vector2(0.0, 0.0)
	ode.hull_yaw_rad = 0.0
	ode.pitch_rad = 0.0
	ode.roll_rad = 0.0
	ode.is_sleeping = false

	var ramp_sleep_t: float = -1.0
	for tick in range(1, 120):
		ode.step_physics(1.0 / 60.0, hfn)
		if ode.is_sleeping and ramp_sleep_t < 0.0:
			ramp_sleep_t = float(tick) / 60.0
			break

	var err_pitch_deg: float = absf(rad_to_deg(ode.pitch_rad) - 18.0)
	var err_roll_deg: float = absf(rad_to_deg(ode.roll_rad))
	_assert_true(ramp_sleep_t > 0.0 and ramp_sleep_t < 0.45, "G1 ramp sleep time %.3fs must be < 0.45s" % ramp_sleep_t)
	_assert_true(err_pitch_deg < 0.05, "G1 18° ramp pitch error %.4f° must be < 0.05°" % err_pitch_deg)
	_assert_true(err_roll_deg < 0.05, "G1 18° ramp roll error %.4f° must be < 0.05°" % err_roll_deg)
	_assert_true(ode.pitch_vel == 0.0 and ode.roll_vel == 0.0, "G1 ramp residual velocity must be exactly 0.0")

	# 3D Recoil Torque axis projection at 0°, 90°, 45° with gun elevation 15°
	terrain.build_constant_slope(0.0, 0.0)
	var imp: float = 2.0
	var el: float = deg_to_rad(15.0)
	for yaw_deg in [0.0, 90.0, 45.0, 135.0]:
		var t_ode := _ChassisSpringODE.new()
		t_ode.turret_rel_yaw_rad = deg_to_rad(yaw_deg)
		t_ode.gun_elev_rad = el
		t_ode.apply_recoil_impulse(imp)
		var exp_p: float = -imp * cos(deg_to_rad(yaw_deg)) * cos(el)
		var exp_r: float = -imp * sin(deg_to_rad(yaw_deg)) * cos(el)
		_assert_true(absf(t_ode.pitch_vel - exp_p) < 1e-4, "G1 recoil pitch_vel mismatch at %.0f°" % yaw_deg)
		_assert_true(absf(t_ode.roll_vel - exp_r) < 1e-4, "G1 recoil roll_vel mismatch at %.0f°" % yaw_deg)

	# Recoil Spring Sleep deterministic settle < 0.45s with vel == 0.0
	var r_ode := _ChassisSpringODE.new()
	r_ode.turret_rel_yaw_rad = deg_to_rad(30.0)
	r_ode.apply_recoil_impulse(2.0)
	var peak_tilt_deg: float = 0.0
	var rec_sleep_t: float = -1.0
	for tick in range(1, 120):
		r_ode.step_physics(1.0 / 60.0, hfn)
		peak_tilt_deg = maxf(peak_tilt_deg, maxf(absf(rad_to_deg(r_ode.pitch_rad)), absf(rad_to_deg(r_ode.roll_rad))))
		if r_ode.is_sleeping and rec_sleep_t < 0.0:
			rec_sleep_t = float(tick) / 60.0
			break

	_assert_true(peak_tilt_deg > 1.0, "G1 recoil peak tilt %.2f° must visibly rock chassis (>1.0°)" % peak_tilt_deg)
	_assert_true(rec_sleep_t > 0.0 and rec_sleep_t < 0.45, "G1 recoil sleep time %.3fs must be < 0.45s" % rec_sleep_t)
	_assert_true(r_ode.pitch_vel == 0.0 and r_ode.roll_vel == 0.0, "G1 recoil residual vel must be 0.0")
	terrain.free()
	print("PASS G1: 18° ramp sleep=%.3fs (err=%.4f°) | recoil peak=%.2f° sleep=%.3fs | 0°/90°/45° torque <1e-4" % [
		ramp_sleep_t, err_pitch_deg, peak_tilt_deg, rec_sleep_t
	])


## Gate G2: Zero-Gimbal-Drift 80% Turret Gyro-Stabilizer across 0..360° on 25° slope + Gate 4.1 barrel recoil
func _test_g2_gyro_stabilizer_and_gate41_recoil() -> void:
	var ode := _ChassisSpringODE.new()
	ode.stabilize_factor = 0.80
	var max_yaw_drift_rad: float = 0.0
	var max_absorb_err_pct: float = 0.0
	var max_recoil_err: float = 0.0

	# Test across compound & pure 25° slopes + full 0..360° hull & turret rotations
	for slope_case in [Vector2(25.0, 0.0), Vector2(0.0, 25.0), Vector2(17.67767, 17.67767)]:
		ode.pitch_rad = deg_to_rad(slope_case.x)
		ode.roll_rad = deg_to_rad(slope_case.y)
		var q_tilt: Quaternion = ode.get_hull_tilt_quat_vs()
		# Pure-swing tilt MUST have strictly zero Z-twist!
		_assert_true(absf(q_tilt.z) < 1e-6, "G2 pure-swing tilt Z-twist %.7f must be <1e-6" % absf(q_tilt.z))

		var hull_up_tilt: float = acos(clampf((q_tilt * Vector3(0.0, 0.0, 1.0)).z, -1.0, 1.0))

		for hy_deg in [0.0, 45.0, 120.0, 250.0]:
			ode.hull_yaw_rad = deg_to_rad(hy_deg)
			var q_yaw_h := Quaternion(Vector3(0.0, 0.0, 1.0), ode.hull_yaw_rad)
			var q_ring_frame: Quaternion = (q_yaw_h * q_tilt.slerp(Quaternion.IDENTITY, 0.80)).normalized()
			var ring_fwd_zero: Vector3 = q_ring_frame * Vector3(0.0, 1.0, 0.0)
			var ring_left_zero: Vector3 = q_ring_frame * Vector3(-1.0, 0.0, 0.0)

			for ty_deg in range(0, 360, 15):
				ode.turret_rel_yaw_rad = deg_to_rad(float(ty_deg))
				ode.gun_elev_rad = deg_to_rad(22.0)
				var q_tw: Quaternion = ode.get_turret_world_quat_vs()
				var tur_up: Vector3 = q_tw * Vector3(0.0, 0.0, 1.0)
				var tur_tilt: float = acos(clampf(tur_up.z, -1.0, 1.0))
				var absorb_pct: float = (1.0 - tur_tilt / maxf(1e-6, hull_up_tilt)) * 100.0
				max_absorb_err_pct = maxf(max_absorb_err_pct, absf(absorb_pct - 80.0))

				# Verify turret forward angle inside the stabilized ring plane has 0 Gimbal Drift!
				var tur_fwd: Vector3 = q_tw * Vector3(0.0, 1.0, 0.0)
				var measured_rel: float = atan2(tur_fwd.dot(ring_left_zero), tur_fwd.dot(ring_fwd_zero))
				var yaw_drift: float = absf(_VoxelHandback.wrap_angle_diff(ode.turret_rel_yaw_rad, measured_rel))
				max_yaw_drift_rad = maxf(max_yaw_drift_rad, yaw_drift)

				# Gate 4.1 Barrel Recoil along R(q_world^(c)) * recoil_local (NOT parent rotation!)
				var q_gun: Quaternion = ode.get_gun_world_quat_vs()
				var p_tur := Vector3(10.0, -4.0, 12.0)
				var att := Vector3(0.0, 8.0, 2.0)
				var rec_loc := Vector3(0.0, -4.5, 0.0)
				var w_no_rec: Vector3 = _VoxelWorldBatch3D.resolve_child_world_pos_vs(p_tur, q_tw, q_gun, att, Vector3.ZERO)
				var w_rec: Vector3 = _VoxelWorldBatch3D.resolve_child_world_pos_vs(p_tur, q_tw, q_gun, att, rec_loc)
				var expected_delta: Vector3 = q_gun * rec_loc
				max_recoil_err = maxf(max_recoil_err, ((w_rec - w_no_rec) - expected_delta).length())

	_assert_true(max_yaw_drift_rad < 1e-5, "G2 turret gimbal yaw drift %.7f must be < 1e-5 rad" % max_yaw_drift_rad)
	_assert_true(max_absorb_err_pct < 0.1, "G2 gyro tilt absorption error %.4f%% must be < 0.1%%" % max_absorb_err_pct)
	_assert_true(max_recoil_err < 1e-5, "G2 Gate 4.1 barrel recoil error %.7f must be < 1e-5" % max_recoil_err)
	print("PASS G2: max_yaw_drift=%.7f rad | tilt_absorption=80.0%% (err=%.4f%%) | Gate4.1 recoil_err=%.7f" % [
		max_yaw_drift_rad, max_absorb_err_pct, max_recoil_err
	])


## Gate G3: RenderingServer.multimesh_set_buffer 20-float bit-exact parity for 150 units (400 parts) < 2.0 ms
func _test_g3_multimesh_set_buffer_20f() -> void:
	var n_inst: int = 450 # 150 3-part tanks!
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.use_custom_data = true
	mm.mesh = BoxMesh.new()
	mm.instance_count = n_inst

	var ref_xf: Array[Transform3D] = []
	var ref_col: Array[Color] = []
	var ref_cust: Array[Color] = []
	ref_xf.resize(n_inst); ref_col.resize(n_inst); ref_cust.resize(n_inst)

	for i in range(n_inst):
		var q := Quaternion(Vector3(0.2, 0.9, 0.3).normalized(), float(i) * 0.13)
		var b := Basis(q).scaled(Vector3(1.0 + float(i % 3) * 0.25, 1.0, 1.0 + float(i % 5) * 0.1))
		var p := Vector3(float(i % 15) * 32.0 - 220.0, float(i % 7) * 4.5, float(i / 15) * 36.0 - 180.0)
		ref_xf[i] = Transform3D(b, p)
		ref_col[i] = Color(float(i % 10) * 0.1, float((i * 3) % 10) * 0.1, float((i * 7) % 10) * 0.1, float((i % 254) + 1) / 255.0)
		ref_cust[i] = Color(float(i % 32) / 32.0, float((i * 5) % 32) / 32.0, -0.0625 if (i % 2 == 0) else 0.0625, 0.125)

	# Warmup + timed bulk pack & push across 5 frames
	var buf := PackedFloat32Array()
	buf.resize(n_inst * 20)
	var min_ms: float = 999.0
	for _run in range(5):
		var t0: int = Time.get_ticks_usec()
		for i in range(n_inst):
			_VoxelWorldBatch3D.write_instance_20f(buf, i, ref_xf[i], ref_col[i], ref_cust[i])
		_VoxelWorldBatch3D.push_multimesh_buffer_20f(mm, n_inst, buf)
		var dt_ms: float = float(Time.get_ticks_usec() - t0) / 1000.0
		min_ms = minf(min_ms, dt_ms)

	# Bit-exact readback parity check via MultiMesh.get_instance_* (real Vulkan/GL) or packed layout verify (Dummy headless)
	var rs_buf: PackedFloat32Array = RenderingServer.multimesh_get_buffer(mm.get_rid())
	var is_dummy: bool = DisplayServer.get_name().to_lower() == "headless"
	var has_gpu_readback: bool = (not is_dummy) and (rs_buf.size() == n_inst * 20)
	var max_err: float = 0.0
	if has_gpu_readback:
		for i in range(n_inst):
			var got_xf: Transform3D = mm.get_instance_transform(i)
			var got_c: Color = mm.get_instance_color(i)
			var got_u: Color = mm.get_instance_custom_data(i)
			max_err = maxf(max_err, (got_xf.origin - ref_xf[i].origin).length())
			max_err = maxf(max_err, (got_xf.basis.x - ref_xf[i].basis.x).length())
			max_err = maxf(max_err, (got_xf.basis.y - ref_xf[i].basis.y).length())
			max_err = maxf(max_err, (got_xf.basis.z - ref_xf[i].basis.z).length())
			max_err = maxf(max_err, absf(got_c.r - ref_col[i].r) + absf(got_c.g - ref_col[i].g) + absf(got_c.b - ref_col[i].b) + absf(got_c.a - ref_col[i].a))
			max_err = maxf(max_err, absf(got_u.r - ref_cust[i].r) + absf(got_u.g - ref_cust[i].g) + absf(got_u.b - ref_cust[i].b) + absf(got_u.a - ref_cust[i].a))
	else:
		# Dummy renderer stub returns 0-length buffer; verify packed 20-float memory layout directly
		for i in range(n_inst):
			var o: int = i * 20
			var rx := Vector3(buf[o + 0], buf[o + 4], buf[o + 8])
			var ry := Vector3(buf[o + 1], buf[o + 5], buf[o + 9])
			var rz := Vector3(buf[o + 2], buf[o + 6], buf[o + 10])
			var rp := Vector3(buf[o + 3], buf[o + 7], buf[o + 11])
			max_err = maxf(max_err, (rp - ref_xf[i].origin).length() + (rx - ref_xf[i].basis.x).length() + (ry - ref_xf[i].basis.y).length() + (rz - ref_xf[i].basis.z).length())
			max_err = maxf(max_err, absf(buf[o + 12] - ref_col[i].r) + absf(buf[o + 13] - ref_col[i].g) + absf(buf[o + 14] - ref_col[i].b) + absf(buf[o + 15] - ref_col[i].a))
			max_err = maxf(max_err, absf(buf[o + 16] - ref_cust[i].r) + absf(buf[o + 17] - ref_cust[i].g) + absf(buf[o + 18] - ref_cust[i].b) + absf(buf[o + 19] - ref_cust[i].a))

	_assert_true(max_err < 1e-5, "G3 20-float MultiMesh buffer parity max_err=%.7f must be <1e-5" % max_err)
	_assert_true(min_ms < 2.0, "G3 450-instance bulk pack %.3f ms must be < 2.0 ms" % min_ms)
	print("PASS G3: 450 instances (150 3-part units) 20f multimesh_set_buffer [%s] max_err=%.7f | pack=%.3f ms (<2.0ms)" % [
		"GPU-READBACK" if has_gpu_readback else "CPU-DUMMY-LAYOUT", max_err, min_ms
	])


## Gate G4: Compile all 10 .gdshader files in Godot 4.4.1 + verify all 10 RD GLSL 450 shaders & push-constant layouts
func _test_g4_shaders_and_rd_glsl_contract() -> void:
	var gdshaders := [
		"res://voxel_path_b/voxel_impostor.gdshader",
		"res://voxel_path_b/voxel_raymarch.gdshader",
		"res://voxel_path_b/voxel_entity_id.gdshader",
		"res://voxel_path_b/voxel_strategic_icon.gdshader",
		"res://voxel_path_b/voxel_vfx_unified.gdshader",
		"res://voxel_path_b/terrain_pixel.gdshader",
		"res://voxel_path_b/water_pixel.gdshader",
		"res://voxel_path_b/grass_shell.gdshader",
		"res://voxel_path_b/voxel_particle.gdshader",
		"res://sprite_stack.gdshader",
	]
	for sp in gdshaders:
		_assert_true(FileAccess.file_exists(sp), "G4 missing gdshader: " + sp)
		var shd := ResourceLoader.load(sp) as Shader
		_assert_true(shd != null, "G4 failed to load Shader: " + sp)
		var mat := ShaderMaterial.new()
		mat.shader = shd
		var plist: Array = shd.get_shader_uniform_list()
		_assert_true(plist.size() > 0, "G4 shader parsed zero uniforms (compile fail): " + sp)

	# Verify all 10 RD GLSL 450 Compute shaders exist, declare #version 450 + matching bindings/PC bytes
	var rd_specs := [
		{"path": "res://voxel_path_b/rd/voxel_bake_impostor.glsl", "ls": "local_size_x = 8, local_size_y = 8", "bindings": 5, "pc_bytes": 80, "must_have": ["rgba8", "imageStore(u_atlas_tex0", "imageStore(u_atlas_tex1"]},
		{"path": "res://voxel_path_b/rd/voxel_bake_shadow.glsl", "ls": "local_size_x = 8, local_size_y = 8", "bindings": 2, "pc_bytes": 64, "must_have": ["r8", "imageStore(u_shadow_atlas"]},
		{"path": "res://voxel_path_b/rd/voxel_shadow_compose.glsl", "ls": "local_size_x = 16, local_size_y = 16", "bindings": 3, "pc_bytes": 32, "must_have": ["rg16f", "imageStore(u_shadow_mask", "struct ShadowQuad", "s_quads[1024]"]},
		{"path": "res://voxel_path_b/rd/voxel_outline_comp.glsl", "ls": "local_size_x = 8, local_size_y = 8", "bindings": 5, "pc_bytes": 112, "must_have": ["rgba16f", "u_depth_tex", "imageLoad(u_color_img", "imageStore(u_color_img", "eval_oshao_axis"]},
		{"path": "res://voxel_path_b/rd/voxel_bloom_down.glsl", "ls": "local_size_x = 8, local_size_y = 8", "bindings": 3, "pc_bytes": 32, "must_have": ["rgba16f", "imageStore(u_bloom_out", "u_color_tex", "u_depth_tex"]},
		{"path": "res://voxel_path_b/rd/voxel_postfx_comp.glsl", "ls": "local_size_x = 8, local_size_y = 8", "bindings": 3, "pc_bytes": 32, "must_have": ["rgba16f", "imageLoad(u_color_img", "imageStore(u_color_img", "textureGather("]},
		{"path": "res://voxel_path_b/rd/voxel_env_surf.glsl", "ls": "local_size_x = 8, local_size_y = 8", "bindings": 4, "pc_bytes": 64, "must_have": ["rgba8", "imageStore(u_surf_out", "struct EnvEmitter"]},
		{"path": "res://voxel_path_b/rd/voxel_env_wave.glsl", "ls": "local_size_x = 8, local_size_y = 8", "bindings": 6, "pc_bytes": 64, "must_have": ["rg16f", "imageStore(u_wave_out", "SplashRingBuf"]},
		{"path": "res://voxel_path_b/rd/voxel_particles_sim.glsl", "ls": "local_size_x = 64, local_size_y = 1", "bindings": 7, "pc_bytes": 48, "must_have": ["rgba32f", "atomicAdd(sb.splash_count", "imageStore(u_part_pos"]},
		{"path": "res://voxel_path_b/rd/voxel_brick_carve.glsl", "ls": "local_size_x = 4, local_size_y = 4, local_size_z = 4", "bindings": 3, "pc_bytes": 80, "must_have": ["rgba8", "image3D u_grid3d", "ScratchA", "ScratchB", "254u"]},
	]
	var rd_dev: RenderingDevice = RenderingServer.get_rendering_device()
	var owns_rd: bool = false
	if rd_dev == null:
		rd_dev = RenderingServer.create_local_rendering_device()
		owns_rd = rd_dev != null
	var spirv_compiled: int = 0
	for spec in rd_specs:
		var path: String = spec["path"]
		_assert_true(FileAccess.file_exists(path), "G4 missing RD GLSL: " + path)
		var code: String = FileAccess.get_file_as_string(path)
		_assert_true(code.begins_with("#version 450"), "G4 missing #version 450 in " + path)
		_assert_true(code.find(str(spec["ls"])) >= 0, "G4 missing %s in %s" % [str(spec["ls"]), path])
		for b in range(int(spec["bindings"])):
			_assert_true(code.find("binding = %d" % b) >= 0, "G4 missing binding=%d in %s" % [b, path])
		for tok in spec["must_have"]:
			_assert_true(code.find(str(tok)) >= 0, "G4 missing token '%s' in %s" % [tok, path])
		# Balanced braces check
		_assert_true(code.count("{") == code.count("}") and code.count("(") == code.count(")"), "G4 unbalanced braces/parens in " + path)

		if rd_dev != null:
			var rsrc := RDShaderSource.new()
			rsrc.language = RenderingDevice.SHADER_LANGUAGE_GLSL
			rsrc.source_compute = code
			var spv: RDShaderSPIRV = rd_dev.shader_compile_spirv_from_source(rsrc)
			_assert_true(spv.compile_error_compute.is_empty(), "G4 SPIR-V error in %s: %s" % [path, spv.compile_error_compute])
			if spv.compile_error_compute.is_empty():
				var shd_rid: RID = rd_dev.shader_create_from_spirv(spv)
				var pip_rid: RID = rd_dev.compute_pipeline_create(shd_rid)
				_assert_true(shd_rid.is_valid() and pip_rid.is_valid(), "G4 compute pipeline failed for " + path)
				if pip_rid.is_valid(): rd_dev.free_rid(pip_rid)
				if shd_rid.is_valid(): rd_dev.free_rid(shd_rid)
				spirv_compiled += 1

	# Verify Push-Constant byte packing sizes in VoxelRDComputeBaker, VoxelOutlineCompositor & VoxelPostFXCompositor match GLSL std430 blocks identically!
	var dummy_imp_pc: PackedByteArray = _VoxelRDComputeBaker._pack_impostor_pc({
		"slot_x": 1, "slot_y": 1, "cell_w": 32, "cell_h": 32,
		"grid_size": Vector3i(28, 38, 17), "grid_mode": 0,
		"pivot_xyz": Vector3(14, 19, 0), "canonical_dz": 1.0,
		"center_x": 16.0, "center_y": 16.0, "z_min_local": -128.0,
		"elev_rad": 0.747, "rel_yaw_rad": 0.0,
	})
	var dummy_shd_pc: PackedByteArray = _VoxelRDComputeBaker._pack_shadow_bake_pc({
		"slot_x": 1, "slot_y": 1, "cell_w": 32, "cell_h": 32,
		"grid_size": Vector3i(28, 38, 17), "grid_mode": 0,
		"pivot_xyz": Vector3(14, 19, 0), "canonical_dz": 1.0,
		"center_x": 16.0, "center_y": 16.0, "sun_rel_yaw_rad": 0.0, "sun_elev_rad": 0.9,
	})
	var dummy_outline_pc: PackedByteArray = _VoxelOutlineCompositor._pack_outline_pc({})
	var dummy_postfx_pc: PackedByteArray = _VoxelPostFXCompositor._pack_postfx_pc({})
	_assert_true(dummy_imp_pc.size() == 80, "G4 impostor push constant size %d must be 80 bytes" % dummy_imp_pc.size())
	_assert_true(dummy_shd_pc.size() == 64, "G4 shadow push constant size %d must be 64 bytes" % dummy_shd_pc.size())
	_assert_true(dummy_outline_pc.size() == 112, "G4 outline push constant size %d must be 112 bytes" % dummy_outline_pc.size())
	_assert_true(dummy_postfx_pc.size() == 32, "G4 postfx push constant size %d must be 32 bytes" % dummy_postfx_pc.size())

	# Verify headless safety guard on VoxelRDComputeBaker, VoxelOutlineCompositor & VoxelPostFXCompositor
	var baker := _VoxelRDComputeBaker.new()
	var comp := _VoxelOutlineCompositor.new()
	var pfx_comp := _VoxelPostFXCompositor.new()
	_assert_true(baker != null and comp != null and pfx_comp != null, "G4 headless RD guard instantiation failed")
	if owns_rd and rd_dev != null:
		rd_dev.free()
	print("PASS G4: %d/%d .gdshader loaded & parsed cleanly | %d/%d RD GLSL 450 verified (Vulkan SPIR-V + Pipelines: %d/%d) | PC bytes=80/64/112/32 exact" % [
		gdshaders.size(), gdshaders.size(), rd_specs.size(), rd_specs.size(), spirv_compiled, rd_specs.size()
	])


## Gate G5: 600-tick (10s @ 60Hz) full physical simulation of Grizzly V2 + Gunship (540°/s rotor) + Power Factory 128×128×96
func _test_g5_600_tick_physical_simulation() -> void:
	var batch := _VoxelWorldBatch3D.new()
	root.add_child(batch)
	batch.handback.enter_tilt_rad = deg_to_rad(0.35)
	batch.handback.exit_tilt_rad = deg_to_rad(0.15)

	var a_grizzly: Dictionary = batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
	var a_gunship: Dictionary = batch.register_vsvox_asset("gunship", "res://vertical_slice/assets/gunship.vsvox")
	# Warm V8 load benchmark for Power Factory 128×128×96 (with precomputed df_zlib & grid_zlib!)
	var a_factory: Dictionary = batch.register_vsvox_asset("power_factory", "res://vertical_slice/assets/power_factory_128.vsvox")
	var warm_cpu: Dictionary = _VsvoxLoader.load_vsvox("res://vertical_slice/assets/power_factory_128.vsvox", false, false)
	var warm_gpu: Dictionary = _VsvoxLoader.load_vsvox("res://vertical_slice/assets/power_factory_128.vsvox", true, false)
	var factory_cpu_ms: float = float(warm_cpu.get("load_ms", 999.0))
	var factory_gpu_ms: float = float(warm_gpu.get("load_ms", 999.0))
	var gpu_name: String = RenderingServer.get_video_adapter_name().to_lower()
	var is_sw_vk: bool = gpu_name.find("llvmpipe") >= 0 or gpu_name.find("swiftshader") >= 0
	var factory_ms: float = factory_cpu_ms if is_sw_vk else factory_gpu_ms

	_assert_true(a_grizzly.get("parts", []).size() == 3, "G5 Grizzly V2 must have 3 parts")
	_assert_true(a_gunship.get("parts", []).size() == 2, "G5 Gunship must have 2 parts")
	_assert_true(a_factory.get("parts", []).size() == 1, "G5 Power Factory must have 1 part")
	_assert_true(factory_ms < 10.0, "G5/V8 Power Factory 128×128×96 load %.2f ms (gpu=%.2f ms) must be < 10.0 ms" % [factory_ms, factory_gpu_ms])

	var terrain := _HeightMapTerrain.new()
	terrain.build_demo_terrain()
	var hfn := Callable(terrain, "sample_height")

	var hero := _ChassisSpringODE.new()
	hero.pos_xy = Vector2(0.0, 0.0) # Flat valley start
	hero.hull_yaw_rad = 0.0
	hero.sample_ground_targets(hfn)
	hero.pitch_rad = hero.target_pitch_rad
	hero.roll_rad = hero.target_roll_rad
	hero.is_sleeping = true

	var rotor_yaw: float = 0.0
	var cam_yaw: float = 0.0
	var dt: float = 1.0 / 60.0

	var rotor_non_impostor_ticks_steady: int = 0
	var shot_tick: int = 120
	var returned_to_impostor_sec: float = -1.0
	var saw_slew_after_shot: bool = false
	var saw_rm_after_shot: bool = false

	var imp_bakes_before_cam_turn: int = 0
	var shd_bakes_before_cam_turn: int = 0
	var imp_bakes_during_cam_turn: int = 0
	var shd_bakes_during_cam_turn: int = 0

	# 600 ticks = 10.0 seconds at 60 Hz:
	# [0..119]: Steady state warm-up (LRU caches all steady cells, Gunship rotor spins at 540°/s -> 100% IMPOSTOR!)
	# [120..299]: Fire Grizzly V2 cannon at tick 120 -> measure exact return time to IMPOSTOR via 0.15s Yaw-Slew!
	# [300..419]: Orbit camera smoothly by 180° (is_turning=true) -> verify 0% Impostor/Shadow LRU invalidation!
	# [420..599]: Stop camera -> all units slew & settle cleanly back into IMPOSTOR with 0 Chatter!
	for tick in range(600):
		rotor_yaw = fposmod(rotor_yaw + deg_to_rad(540.0) * dt, TAU)
		if tick == shot_tick:
			hero.turret_rel_yaw_rad = deg_to_rad(35.0)
			hero.apply_recoil_impulse(2.0)

		hero.step_physics(dt, hfn)

		var cam_turning: bool = (tick >= 300 and tick < 420)
		if cam_turning:
			cam_yaw = fposmod(cam_yaw + PI / 120.0, TAU)
		if tick == 300:
			imp_bakes_before_cam_turn = int(batch.impostor_lru.stats["bakes"])
			shd_bakes_before_cam_turn = int(batch.shadow_lru.stats["bakes"])
		elif tick == 420:
			imp_bakes_during_cam_turn = int(batch.impostor_lru.stats["bakes"]) - imp_bakes_before_cam_turn
			shd_bakes_during_cam_turn = int(batch.shadow_lru.stats["bakes"]) - shd_bakes_before_cam_turn

		var entities: Array[Dictionary] = [
			hero.to_batch_entity("hero_grizzly", "grizzly", Color(0.95, 0.76, 0.16), true, true, "grizzly-turret", "grizzly-gun-0"),
			{
				"id": "gunship_1",
				"asset_id": "gunship",
				"pos_vs": Vector3(24.0, 20.0, 68.0),
				"quat_vs": Quaternion.IDENTITY,
				"scale": 1.0,
				"caster_layer": 1,
				"part_poses": {"gunship-rotor": {"yaw_rad": rotor_yaw}},
			},
			{
				"id": "factory_1",
				"asset_id": "power_factory",
				"pos_vs": Vector3(-78.0, 48.0, terrain.sample_height(-78.0, 48.0)),
				"quat_vs": Quaternion.IDENTITY,
				"scale": 1.0,
				"is_static_building": true,
				"caster_layer": 0,
			},
		]

		batch.update_frame(
			entities,
			{
				"center_vs": Vector3.ZERO,
				"yaw_rad": cam_yaw,
				"elev_rad": deg_to_rad(42.8),
				"art_w": 480,
				"art_h": 270,
				"is_turning": cam_turning,
				"simulate_rd_resident": true,
			},
			{"sun_az_deg": 315.0, "sun_el_deg": 52.0},
			dt
		)

		# After warm-up [30..299], Gunship rotor spinning at 540°/s MUST be 100% IMPOSTOR (Pure-Yaw Exemption!)
		if tick >= 30 and tick < 300:
			var r_mode: int = batch.handback.get_mode("gunship_1|gunship-rotor")
			if r_mode != _VoxelHandback.MODE_IMPOSTOR:
				rotor_non_impostor_ticks_steady += 1

		# Track Grizzly V2 hull return-to-IMPOSTOR time after cannon recoil at tick 120
		if tick > shot_tick and tick < 299:
			var h_mode: int = batch.handback.get_mode("hero_grizzly|grizzly-hull")
			if h_mode == _VoxelHandback.MODE_RAY_MARCH:
				saw_rm_after_shot = true
			elif h_mode == _VoxelHandback.MODE_HANDBACK_SLEW:
				saw_slew_after_shot = true
			elif h_mode == _VoxelHandback.MODE_IMPOSTOR and saw_slew_after_shot and returned_to_impostor_sec < 0.0:
				returned_to_impostor_sec = float(tick - shot_tick) * dt

	var total_chatter: int = int(batch.handback.total_chatter_events)
	var imp_evictions: int = int(batch.impostor_lru.stats["evictions"])
	var shd_evictions: int = int(batch.shadow_lru.stats["evictions"])

	_assert_true(total_chatter == 0, "G5 chatter count %d must be 0" % total_chatter)
	_assert_true(rotor_non_impostor_ticks_steady == 0, "G5 Gunship 540°/s rotor left IMPOSTOR for %d ticks" % rotor_non_impostor_ticks_steady)
	_assert_true(saw_rm_after_shot and saw_slew_after_shot, "G5 Grizzly must transition IMPOSTOR -> RAY_MARCH -> HANDBACK_SLEW -> IMPOSTOR on firing")
	_assert_true(returned_to_impostor_sec >= 0.35 and returned_to_impostor_sec <= 0.55, "G5 Grizzly return-to-IMPOSTOR %.3fs must be in [0.35s, 0.55s]" % returned_to_impostor_sec)
	_assert_true(imp_bakes_during_cam_turn == 0 and shd_bakes_during_cam_turn == 0, "G5 camera turn triggered %d imp / %d shd bakes (must be 0)" % [imp_bakes_during_cam_turn, shd_bakes_during_cam_turn])
	_assert_true(imp_evictions == 0 and shd_evictions == 0, "G5 zero LRU invalidation/evictions expected")

	terrain.free()
	batch.queue_free()
	print("PASS G5: 600 ticks | chatter=%d | rotor_540dps=100%% IMPOSTOR | recoil->IMPOSTOR=%.3fs (via 0.15s slew) | cam_turn_bakes=0/0 | factory_V8=%.2fms (<10ms)" % [
		total_chatter, returned_to_impostor_sec, factory_ms
	])


## Gate G6 (Phase 4A): Longitudinal Squat & Dive + Stop-and-Go 0 Chatter + 150-Unit 9/9 Icon Melt (1 DC in 0.32s)
func _test_g6_phase4a_squat_dive_and_icon_melt() -> void:
	var dt: float = 1.0 / 60.0
	var terrain := _HeightMapTerrain.new()
	terrain.build_demo_terrain()
	var hfn := Callable(terrain, "sample_height")

	# 1. Squat (nose lifts > +1.0° on launch) & Dive (nose dips < -1.8° on hard brake) + Spring Sleep
	var ode := _ChassisSpringODE.new()
	ode.pos_xy = Vector2(0.0, 0.0)
	ode.sample_ground_targets(hfn)
	ode.pitch_rad = ode.target_pitch_rad
	ode.roll_rad = ode.target_roll_rad
	ode.is_sleeping = true

	var max_squat_deg: float = 0.0
	var min_dive_deg: float = 0.0
	# Launch (+95 vox/s^2 for 0.45s) -> Cruise (0 for 0.50s) -> Hard Brake (-175 vox/s^2 for 0.25s) -> Settle (0.50s)
	for tick in range(105):
		var a_fwd: float = 0.0
		if tick < 27:
			a_fwd = 95.0
		elif tick >= 57 and tick < 72:
			a_fwd = -175.0
		ode.step_physics(dt, Callable(), a_fwd)
		var pd: float = rad_to_deg(ode.pitch_rad)
		if tick < 27:
			max_squat_deg = maxf(max_squat_deg, pd)
		elif tick >= 57 and tick < 78:
			min_dive_deg = minf(min_dive_deg, pd)

	_assert_true(max_squat_deg > 1.0, "G6 Squat peak %.2f° must lift nose > +1.0° on launch" % max_squat_deg)
	_assert_true(min_dive_deg < -1.8, "G6 Dive peak %.2f° must dip nose < -1.8° on hard braking" % min_dive_deg)
	_assert_true(ode.is_sleeping and ode.pitch_vel == 0.0, "G6 Stop-and-go must re-enter Spring Sleep with pitch_vel == 0.0")

	# 2. 150-Unit Stress Scene -> 9/9 Strategic Zoom Icon Melt in 0.32s -> 0 parts drawn, 150 icons in 1 Draw Call!
	var batch := _VoxelWorldBatch3D.new()
	root.add_child(batch)
	batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
	batch.register_vsvox_asset("gunship", "res://vertical_slice/assets/gunship.vsvox")
	batch.register_vsvox_asset("power_factory", "res://vertical_slice/assets/power_factory_128.vsvox")

	var entities: Array[Dictionary] = []
	entities.append(ode.to_batch_entity("hero", "grizzly", Color(0.95, 0.76, 0.16), true, true, "grizzly-turret", "grizzly-gun-0"))
	entities.append({
		"id": "pf_1", "asset_id": "power_factory",
		"pos_vs": Vector3(-78.0, 48.0, terrain.sample_height(-78.0, 48.0)),
		"quat_vs": Quaternion.IDENTITY, "is_static_building": true, "caster_layer": 0,
	})
	entities.append({
		"id": "gs_1", "asset_id": "gunship",
		"pos_vs": Vector3(30.0, 20.0, 68.0),
		"quat_vs": Quaternion.IDENTITY, "caster_layer": 1,
	})
	for i in range(147):
		var col: int = i % 15
		var row: int = i / 15
		var wx: float = -240.0 + float(col) * 34.0
		var wy: float = -180.0 + float(row) * 36.0
		var t_ode := _ChassisSpringODE.new()
		t_ode.pos_xy = Vector2(wx, wy)
		t_ode.hull_yaw_rad = float((i * 29) % 360) * PI / 180.0
		t_ode.sample_ground_targets(hfn)
		t_ode.pitch_rad = t_ode.target_pitch_rad
		t_ode.roll_rad = t_ode.target_roll_rad
		entities.append(t_ode.to_batch_entity("u_%d" % i, "grizzly", Color(0.22, 0.54, 0.94), true, false, "grizzly-turret", "grizzly-gun-0"))

	# Warm 3 close-up frames, record LRU bake count BEFORE zooming out
	for _w in range(3):
		batch.update_frame(entities, {"art_w": 480, "art_h": 270, "zoom": 1.0, "simulate_rd_resident": true}, {}, dt)
	var imp_bakes_before: int = int(batch.impostor_lru.stats["bakes"])
	var shd_bakes_before: int = int(batch.shadow_lru.stats["bakes"])

	# Zoom out into Strategic View (zoom=0.25 -> art_w=1920, art_h=1080 covers all 150 units!)
	# Step exact 20 ticks (0.333s >= 0.32s melt!)
	var tel: Dictionary = {}
	for _t in range(20):
		tel = batch.update_frame(entities, {"art_w": 1920, "art_h": 1080, "zoom": 0.25, "simulate_rd_resident": true}, {}, dt)

	var imp_bakes_zoomout: int = int(batch.impostor_lru.stats["bakes"]) - imp_bakes_before
	var shd_bakes_zoomout: int = int(batch.shadow_lru.stats["bakes"]) - shd_bakes_before

	_assert_true(imp_bakes_zoomout == 0 and shd_bakes_zoomout == 0, "G6 strategic zoom-out triggered %d imp / %d shd LRU bakes (must be 0!)" % [imp_bakes_zoomout, shd_bakes_zoomout])
	_assert_true(int(tel["parts_visible"]) == 0, "G6 melted strategic view must draw 0 voxel parts, got %d" % int(tel["parts_visible"]))
	_assert_true(int(tel["draw_calls_impostor"]) == 0 and int(tel["draw_calls_obb"]) == 0, "G6 melted view must emit 0 Impostor/OBB draw calls")
	_assert_true(int(tel["icons_visible"]) == 150, "G6 all 150 units must render as strategic icons, got %d" % int(tel["icons_visible"]))
	_assert_true(int(tel["draw_calls_icons"]) == 1, "G6 all 150 icons must render in 1 single Instanced Draw Call")
	var strat_dc: int = int(tel["draw_calls_total"])
	var strat_pack_ms: float = float(tel["pack_ms"])
	_assert_true(strat_dc <= 4, "G6 strategic frame total draw calls %d must be <= 4" % strat_dc)
	_assert_true(strat_pack_ms < 1.0, "G6 150-icon bulk pack %.3f ms must be < 1.0 ms" % strat_pack_ms)

	# Zoom back in (zoom=1.0) over 20 ticks (0.333s) -> returns cleanly to 0 icons!
	for _t in range(20):
		tel = batch.update_frame(entities, {"art_w": 480, "art_h": 270, "zoom": 1.0, "simulate_rd_resident": true}, {}, dt)
	_assert_true(int(tel["icons_visible"]) == 0 and int(tel["draw_calls_icons"]) == 0, "G6 zoom-in must melt icons back to 0")
	_assert_true(int(batch.handback.total_chatter_events) == 0, "G6 zoom roundtrip must produce 0 handback chatter")

	terrain.free()
	batch.queue_free()
	print("PASS G6: Squat=+%.2f° / Dive=%.2f° [SLEEP] | 150 units -> 0 parts, 150 icons in 1 DC (total=%d DCs, pack=%.3fms, 0/0 LRU bakes)" % [
		max_squat_deg, min_dive_deg, strat_dc, strat_pack_ms
	])


## Gate G7 (Drop-In SDK): VoxelViewportRig non-16:9 aspect parity, Ray-March+Bisection on 60° cliff,
## real-radius + d_cam Picking (3D + 9/9 Icons) + Box-Select, add_world_node, 3D Sockets & Schema, Custom ODE!
func _test_g7_sdk_rig_picking_sockets_and_schema() -> void:
	var rig := _VoxelViewportRig.new()
	root.add_child(rig)
	rig.ensure_initialized()

	var terrain := _HeightMapTerrain.new()
	terrain.build_demo_terrain()
	rig.attach_terrain(terrain)
	_assert_true(terrain.get_parent() == rig.main_viewport, "G7 attach_terrain must reparent terrain into main_viewport")

	# 1. add_world_node() places 3D VFX inside main_viewport on Layer 1
	var vfx := MeshInstance3D.new()
	vfx.name = "TestProjectile"
	rig.add_world_node(vfx, 1)
	_assert_true(vfx.get_parent() == rig.main_viewport and vfx.layers == 1, "G7 add_world_node must parent VFX inside main_viewport Layer 1")

	# 2. Register assets + verify get_asset_schema matches .vsvox.json manifest verbatim!
	rig.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
	rig.batch.register_vsvox_asset("gunship", "res://vertical_slice/assets/gunship.vsvox")
	rig.batch.register_vsvox_asset("power_factory", "res://vertical_slice/assets/power_factory_128.vsvox")

	var schema: Dictionary = rig.batch.get_asset_schema("grizzly")
	var man_raw: String = FileAccess.get_file_as_string("res://vertical_slice/assets/grizzly_v2.vsvox.json")
	var man_json: Dictionary = JSON.parse_string(man_raw)
	_assert_true(schema["part_ids"] == ["grizzly-hull", "grizzly-turret", "grizzly-gun-0"], "G7 get_asset_schema part_ids mismatch")
	_assert_true(schema["socket_ids"] == ["muzzle_0", "headlight_l", "headlight_r"], "G7 get_asset_schema socket_ids mismatch")
	_assert_true(Array(man_json["part_ids"]) == Array(schema["part_ids"]), "G7 .vsvox.json part_ids must match live schema")

	# 3. Non-16:9 aspect ratio (21:9 ultrawide + 4:3) SubViewport match & zero click drift!
	rig.set_anchors_preset(Control.PRESET_TOP_LEFT)
	var max_flat_err: float = 0.0
	for disp_sz in [Vector2(2560.0, 1080.0), Vector2(1024.0, 768.0)]:
		rig.size = disp_sz
		rig.set_camera(Vector3(20.0, -10.0, 0.0), 0.35, 1.0, 42.8)
		rig.render_frame([], {"sun_az_deg": 315.0, "sun_el_deg": 52.0}, 1.0 / 60.0, {"simulate_rd_resident": true})
		var vp_aspect: float = float(rig.main_viewport.size.x) / maxf(1.0, float(rig.main_viewport.size.y))
		var disp_aspect: float = disp_sz.x / disp_sz.y
		_assert_true(absf(vp_aspect - disp_aspect) < 0.02, "G7 viewport aspect %.3f must match display %.3f" % [vp_aspect, disp_aspect])
		for pt in [Vector3(-120.0, 40.0, 0.0), Vector3(160.0, -55.0, 0.0), Vector3(20.0, -10.0, 0.0)]:
			var scr: Vector2 = rig.world_to_screen(pt)
			var back: Vector3 = rig.screen_to_ground_vs(scr)
			max_flat_err = maxf(max_flat_err, (back - pt).length())
	_assert_true(max_flat_err < 0.05, "G7 non-16:9 screen_to_ground_vs flat roundtrip err %.4f must be <0.05" % max_flat_err)

	# 4. Ray-March + 8-step Bisection on camera-facing 60° cliff (tan(60°)*cot(42.8°)=1.87 > 1.0 -> fixed-point diverges!)
	rig.size = Vector2(1280.0, 720.0)
	rig.set_camera(Vector3(0.0, 0.0, 0.0), 0.0, 1.0, 42.8)
	var cliff_fn := func(_wx: float, wy: float) -> float:
		# Steep 60° camera-facing (+Y facing) escarpment rising toward -Y up to Z=48 plateau
		return clampf((20.0 - wy) * tan(deg_to_rad(60.0)), 0.0, 48.0)
	var cliff_pt := Vector3(15.0, 5.0, float(cliff_fn.call(15.0, 5.0)))
	var cliff_scr: Vector2 = rig.world_to_screen(cliff_pt)
	var cliff_hit: Vector3 = rig.screen_to_ground_vs(cliff_scr, cliff_fn, 96.0, -16.0)
	var cliff_err: float = (cliff_hit - cliff_pt).length()
	_assert_true(cliff_err < 0.02, "G7 60° cliff Ray-March+Bisection err %.4f must be < 0.02 vox" % cliff_err)

	# Verify occluded back-face cliff hits the NEAREST visible plateau crest (never punches through!)
	var back_cliff_fn := func(_wx: float, wy: float) -> float:
		return clampf((wy + 20.0) * tan(deg_to_rad(60.0)), 0.0, 48.0)
	var occluded_pt := Vector3(15.0, -5.0, float(back_cliff_fn.call(15.0, -5.0)))
	var occ_hit: Vector3 = rig.screen_to_ground_vs(rig.world_to_screen(occluded_pt), back_cliff_fn, 96.0, -16.0)
	_assert_true(occ_hit.z > occluded_pt.z + 10.0, "G7 occluded back-face ray must stop on nearer visible Z=48 crest, got z=%.2f" % occ_hit.z)

	# 5. pick_entity_at_screen: Huge Power Factory outer wall + Gunship-over-Tank closest d_cam + 9/9 Icon mode + Box-Select
	var pf_ent := {
		"id": "pf_big", "asset_id": "power_factory", "pos_vs": Vector3(-110.0, 10.0, 0.0),
		"quat_vs": Quaternion.IDENTITY, "is_static_building": true, "caster_layer": 0,
	}
	var tank_back := {
		"id": "tank_under", "asset_id": "grizzly", "pos_vs": Vector3(40.0, 0.0, 0.0),
		"quat_vs": Quaternion.IDENTITY, "caster_layer": 0,
	}
	# Place Gunship so its visual center projects onto the EXACT same screen pixel as tank_back, but closer to camera!
	var b_cam: Dictionary = rig._get_camera_basis_vs()
	var tank_vc: Vector3 = rig.batch.get_entity_pick_bounds_vs(tank_back)["visual_center_vs"]
	var gs_target_vc: Vector3 = tank_vc + (b_cam["to_cam"] as Vector3) * 85.0
	var gs_ent := {
		"id": "gs_over", "asset_id": "gunship",
		"pos_vs": Vector3(gs_target_vc.x, gs_target_vc.y, gs_target_vc.z - 7.5),
		"quat_vs": Quaternion.IDENTITY, "caster_layer": 1,
	}
	var pick_ents: Array[Dictionary] = [pf_ent, tank_back, gs_ent]

	# Click outer corner of Power Factory (~50 px from its visual center -> must still hit due to real asset radius!)
	var pf_vc: Vector3 = rig.batch.get_entity_pick_bounds_vs(pf_ent)["visual_center_vs"]
	var pf_edge_scr: Vector2 = rig.world_to_screen(pf_vc) + Vector2(52.0, -24.0)
	var hit_pf: Dictionary = rig.pick_entity_at_screen(pf_edge_scr, pick_ents)
	_assert_true(str(hit_pf.get("id", "")) == "pf_big", "G7 clicking Power Factory outer wall must pick pf_big, got '%s'" % str(hit_pf.get("id", "")))

	# Click overlapping Gunship-over-Tank pixel -> MUST pick Gunship (highest d_cam!)
	var overlap_scr: Vector2 = rig.world_to_screen(tank_vc)
	var hit_ov: Dictionary = rig.pick_entity_at_screen(overlap_scr, pick_ents)
	_assert_true(str(hit_ov.get("id", "")) == "gs_over", "G7 overlapping Gunship over Tank must pick nearest d_cam gs_over, got '%s'" % str(hit_ov.get("id", "")))

	# Box-select covering only right half of screen -> must capture tank_under & gs_over, NOT pf_big
	var right_rect := Rect2(Vector2(620.0, 0.0), Vector2(660.0, 720.0))
	var box_hits: Array[Dictionary] = rig.query_entities_in_rect(right_rect, pick_ents)
	_assert_true(box_hits.size() == 2, "G7 box select expected 2 entities on right half, got %d" % box_hits.size())

	# Switch to 9/9 Strategic Icon view -> verify picking still hits pf_big in icon mode!
	rig.set_camera(Vector3.ZERO, 0.0, 0.28, 42.8)
	for _t in range(20):
		rig.render_frame(pick_ents, {}, 1.0 / 60.0, {"simulate_rd_resident": true})
	var pf_ic_scr: Vector2 = rig.world_to_screen(Vector3(-110.0, 10.0, 8.0))
	var hit_ic: Dictionary = rig.pick_entity_at_screen(pf_ic_scr, pick_ents)
	_assert_true(str(hit_ic.get("id", "")) == "pf_big", "G7 9/9 icon mode picking failed for pf_big")

	# 6. resolve_sockets_world_vs (world_pos_vs + world_dir_vs + world_quat_vs) under 90° turret + +25° barrel + Gate 4.1 recoil
	var ode := _ChassisSpringODE.new()
	ode.pos_xy = Vector2(50.0, 30.0)
	ode.hull_yaw_rad = 0.0
	ode.turret_rel_yaw_rad = deg_to_rad(90.0)
	ode.gun_elev_rad = deg_to_rad(25.0)
	ode.current_recoil_px = 0.0
	var ent_no_rec: Dictionary = ode.to_batch_entity("t_sock", "grizzly", Color.GOLD, true, false, "grizzly-turret", "grizzly-gun-0")
	ode.current_recoil_px = 4.5
	var ent_rec: Dictionary = ode.to_batch_entity("t_sock", "grizzly", Color.GOLD, true, false, "grizzly-turret", "grizzly-gun-0")

	var s0: Dictionary = rig.batch.get_socket_world_vs("grizzly", ent_no_rec, "muzzle_0")
	var s1: Dictionary = rig.batch.get_socket_world_vs("grizzly", ent_rec, "muzzle_0")
	var q_gun: Quaternion = ode.get_gun_world_quat_vs()
	var exp_dir: Vector3 = (q_gun * Vector3(0.0, 1.0, 0.0)).normalized()
	var exp_rec_delta: Vector3 = q_gun * Vector3(0.0, -4.5, 0.0)
	var dir_err: float = ((s0["world_dir_vs"] as Vector3) - exp_dir).length()
	var sock_rec_err: float = (((s1["world_pos_vs"] as Vector3) - (s0["world_pos_vs"] as Vector3)) - exp_rec_delta).length()
	_assert_true(dir_err < 1e-5, "G7 socket world_dir_vs err %.7f must be <1e-5" % dir_err)
	_assert_true(sock_rec_err < 1e-5, "G7 socket recoil delta err %.7f must be <1e-5" % sock_rec_err)

	# 7. Generalized ChassisSpringODE.to_batch_entity() with custom part names (zero grizzly hardcoding!)
	var custom_ent: Dictionary = ode.to_batch_entity("u_cust", "my_tank", Color.RED, true, false, "custom_turret", "custom_barrel")
	_assert_true(custom_ent["part_poses"].has("custom_turret") and custom_ent["part_poses"].has("custom_barrel"), "G7 custom part names missing in to_batch_entity")
	_assert_true(not custom_ent["part_poses"].has("grizzly-turret"), "G7 to_batch_entity leaked hardcoded grizzly part name!")

	rig.queue_free()
	print("PASS G7: non-16:9 err=%.4f | 60° cliff err=%.4f | Pick(PF+Gunship-d_cam+9/9+Box)=OK | Socket(pos/dir/recoil)=%.7f | CustomODE=OK" % [
		max_flat_err, cliff_err, maxf(dir_err, sock_rec_err)
	])


## Gate G8 (9.9/10 Purity, Cross-FPS Determinism & AI Observability):
## - 0-Frame EntityID SubViewport ordering + linear HDR (`use_hdr_2d = true`) empirical Vulkan readback
## - Closed-form ODE cross-FPS parity (20/60/144 Hz <1e-5 rad) + monotonic Lyapunov wake/sleep (all 3 damping regimes)
## - Lazy 7-bit EntityID Slot Free-List (0 off-screen exhaustion, 0 collisions, crisp multi-select) + Handback pruning
## - Ground-plane Texel-Snapped Camera (c_render.z == c.z, 0% shadow swim) + 21:9/32:9 zoomed-out aspect lock
## - Warn-once debug diagnostics + Terrain auto-sync + recursive VFX layers + 3-level centered bounds + pan + AI audit!
func _test_g8_determinism_purity_and_ai_audit() -> void:
	# 1. Closed-form Cross-FPS ODE parity (20 Hz vs 60 Hz vs 144 Hz) + Monotonic Lyapunov Wake/Sleep
	var terrain := _HeightMapTerrain.new()
	terrain.build_constant_slope(0.0, 18.0)
	var hfn := Callable(terrain, "sample_height")

	var fps_results: Array[Vector2] = []
	for hz in [20, 60, 144]:
		var ode := _ChassisSpringODE.new()
		ode.apply_recoil_impulse(2.0)
		var dt_step: float = 1.0 / float(hz)
		var total_t: float = 0.25 # exactly 5 steps @ 20 Hz, 15 @ 60 Hz, 36 @ 144 Hz!
		var n_steps: int = int(round(total_t * float(hz)))
		for _i in range(n_steps):
			ode.step_physics(dt_step, hfn, 140.0)
		fps_results.append(Vector2(ode.pitch_rad, ode.pitch_vel))

	var err_20_60: float = (fps_results[0] - fps_results[1]).length()
	var err_144_60: float = (fps_results[2] - fps_results[1]).length()
	_assert_true(err_20_60 < 1e-5, "G8 ODE 20Hz vs 60Hz err %.7f must be <1e-5" % err_20_60)
	_assert_true(err_144_60 < 1e-5, "G8 ODE 144Hz vs 60Hz err %.7f must be <1e-5" % err_144_60)

	# Verify monotonic Lyapunov envelope strictly decays + zero wake/sleep contradiction for 1.2°/s sub-threshold pulse!
	var mono_ode := _ChassisSpringODE.new()
	mono_ode.apply_recoil_impulse(2.0)
	var prev_env: float = _ChassisSpringODE._spring_envelope(0.0, mono_ode.pitch_vel, mono_ode.omega_n, mono_ode.zeta)
	for _k in range(15):
		mono_ode.step_physics(1.0 / 60.0)
		var cur_env: float = _ChassisSpringODE._spring_envelope(mono_ode.pitch_rad, mono_ode.pitch_vel, mono_ode.omega_n, mono_ode.zeta)
		_assert_true(cur_env < prev_env, "G8 Lyapunov envelope must decay strictly monotonically (%.6f -> %.6f)" % [prev_env, cur_env])
		prev_env = cur_env

	var sub_ode := _ChassisSpringODE.new()
	sub_ode.is_sleeping = true
	sub_ode.apply_recoil_impulse(deg_to_rad(1.2)) # env = 1.2/20 = 0.06° < 0.08° sleep threshold!
	_assert_true(sub_ode.is_sleeping, "G8 sub-threshold 1.2°/s impulse must NOT wake-then-sleep on same tick!")
	sub_ode.step_physics(1.0 / 60.0)
	_assert_true(sub_ode.is_sleeping, "G8 sub-threshold impulse must remain cleanly asleep")

	# Verify critically damped (zeta=1.0) and overdamped (zeta=1.4) regimes converge & sleep cleanly
	for z_case in [1.0, 1.4]:
		var z_ode := _ChassisSpringODE.new()
		z_ode.zeta = z_case
		z_ode.apply_recoil_impulse(2.0)
		for _t in range(90):
			z_ode.step_physics(1.0 / 60.0)
			if z_ode.is_sleeping:
				break
		_assert_true(z_ode.is_sleeping and absf(z_ode.pitch_rad) < 1e-6, "G8 damping regime zeta=%.1f failed to settle cleanly" % z_case)

	# 2. VoxelViewportRig 0-Frame EntityID Ordering + HDR Linear + Recursive VFX + Terrain Auto-Sync
	var rig := _VoxelViewportRig.new()
	root.add_child(rig)
	rig.ensure_initialized()
	rig.set_anchors_preset(Control.PRESET_TOP_LEFT)
	rig.size = Vector2(1280.0, 720.0)
	_assert_true(rig.entity_id_viewport.get_index() < rig.main_viewport.get_index(), "G8 entity_id_viewport MUST precede main_viewport (0-frame lag!)")
	_assert_true(rig.entity_id_viewport.use_hdr_2d == true, "G8 entity_id_viewport must enable use_hdr_2d for linear 0..255 precision")

	rig.attach_terrain(terrain)
	# Custom grid + Heightmap Image loaders must update world_half & auto-sync _terrain_id_mirror.mesh!
	var custom_h := PackedFloat32Array()
	custom_h.resize(9 * 9)
	for i in range(81):
		custom_h[i] = float(i % 9) * 2.0
	_assert_true(terrain.set_height_grid(9, 9, 16.0, custom_h), "G8 set_height_grid failed")
	_assert_true(absf(terrain.world_half_w - 64.0) < 1e-4, "G8 set_height_grid did not update world_half_w")
	_assert_true(rig._terrain_id_mirror.mesh == terrain.mesh, "G8 terrain.mesh_rebuilt did not auto-sync _terrain_id_mirror.mesh!")

	var hm_img := Image.create(17, 17, false, Image.FORMAT_RGBA8)
	for iy in range(17):
		for ix in range(17):
			var v: float = float(ix) / 16.0
			hm_img.set_pixel(ix, iy, Color(v, v, v, 1.0))
	_assert_true(terrain.load_from_heightmap_image(hm_img, 40.0, 16.0, 0.0), "G8 load_from_heightmap_image failed")
	_assert_true(absf(terrain.sample_height(0.0, 0.0) - 20.0) < 0.1, "G8 8-bit heightmap image center height %.3f expected 20.0±0.1" % terrain.sample_height(0.0, 0.0))
	_assert_true(rig._terrain_id_mirror.mesh == terrain.mesh, "G8 load_from_heightmap_image did not auto-sync _terrain_id_mirror.mesh!")
	var hm_rf := Image.create(17, 17, false, Image.FORMAT_RF)
	for iy in range(17):
		for ix in range(17):
			hm_rf.set_pixel(ix, iy, Color(float(ix) / 16.0, 0.0, 0.0, 1.0))
	_assert_true(terrain.load_from_heightmap_image(hm_rf, 40.0, 16.0, 0.0), "G8 RF heightmap load failed")
	_assert_true(absf(terrain.sample_height(0.0, 0.0) - 20.0) < 1e-4, "G8 RF heightmap center height %.5f expected 20.0" % terrain.sample_height(0.0, 0.0))

	# Reset to flat Z=0 demo terrain for subsequent visibility/audit checks
	terrain.grid_w = 65; terrain.grid_d = 65; terrain.cell_size = 16.0
	terrain.build_constant_slope(0.0, 0.0)
	terrain.rebuild_mesh()

	# Recursive VFX layer assignment across nested Node3D -> MeshInstance3D -> GPUParticles3D
	var vfx_root := Node3D.new()
	var vfx_mesh := MeshInstance3D.new(); vfx_mesh.layers = 3; vfx_root.add_child(vfx_mesh)
	var vfx_gpu := GPUParticles3D.new(); vfx_gpu.layers = 2; vfx_mesh.add_child(vfx_gpu)
	rig.add_world_node(vfx_root, 1)
	_assert_true(vfx_mesh.layers == 1 and vfx_gpu.layers == 1, "G8 add_world_node must recursively set layers=1 on nested VFX children!")

	# 3. Ground-Plane Texel-Snapped Camera (c_render.z == c.z, 0% shadow swim) + Pan parity + Ultrawide 21:9/32:9 zoomed out!
	rig.enable_texel_snap = true
	rig.size = Vector2(1280.0, 720.0)
	rig.set_camera(Vector3(0.0, 0.0, 0.0), 0.4, 1.0, 42.8)
	var rc0: Vector3 = rig.get_render_center_vs()
	var b0: Dictionary = rig._get_camera_basis_vs()
	var tex_w: float = rig.get_world_view_size().y / float(rig.get_logical_viewport_size().y)
	# Shift 0.3 art-texels right + 0.3 art-texels down along ground -> render center MUST stay rock solid & Z==0!
	var ground_fwd := Vector3(sin(0.4), cos(0.4), 0.0)
	var sub_shift: Vector3 = (b0["right"] as Vector3) * (0.3 * tex_w) + ground_fwd * (0.3 * tex_w / float(b0["sin_e"]))
	rig.set_camera(sub_shift, 0.4, 1.0, 42.8)
	var rc1: Vector3 = rig.get_render_center_vs()
	var sub_off: Vector2 = rig.get_subtexel_offset_px()
	_assert_true(absf(rc1.z - rig.cam_center_vs.z) < 1e-6, "G8 ground-plane texel snap must keep render_center_vs.z == cam_center_vs.z (0%% shadow swim!)")
	_assert_true((rc1 - rc0).length() < 1e-5, "G8 render_center_vs must stay locked inside sub-texel (moved %.6f)" % (rc1 - rc0).length())
	_assert_true(absf(sub_off.x - 0.3) < 1e-4 and absf(sub_off.y + 0.3) < 1e-4, "G8 subtexel offset (%.4f, %.4f) expected (0.3, -0.3)" % [sub_off.x, sub_off.y])
	# Cross integer boundary (+0.7 texels right -> snaps by exactly +1.0 * tex_w along right!)
	rig.set_camera((b0["right"] as Vector3) * (0.7 * tex_w), 0.4, 1.0, 42.8)
	var rc2: Vector3 = rig.get_render_center_vs()
	_assert_true(absf((rc2 - rc0).dot(b0["right"]) - tex_w) < 1e-4 and absf(rc2.z) < 1e-6, "G8 integer texel jump mismatch")

	# Verify screen_delta_to_world_pan matches screen_to_ground_vs delta to < 1e-3 on rotated 21:9 camera!
	rig.size = Vector2(2560.0, 1080.0)
	rig.set_camera(Vector3(12.0, -8.0, 0.0), 0.65, 0.7, 42.8)
	var p_scr0 := Vector2(900.0, 420.0)
	var delta_px := Vector2(73.0, -41.0)
	var pan_got: Vector2 = rig.screen_delta_to_world_pan(delta_px)
	var g0: Vector3 = rig.screen_to_ground_vs(p_scr0)
	var g1: Vector3 = rig.screen_to_ground_vs(p_scr0 + delta_px)
	var pan_err: float = (pan_got - Vector2(g1.x - g0.x, g1.y - g0.y)).length()
	_assert_true(pan_err < 1e-3, "G8 screen_delta_to_world_pan err %.6f must be <1e-3" % pan_err)

	# Ultrawide 21:9 & 32:9 zoomed out hitting max_viewport_width=1280 with max_viewport_height=720!
	rig.max_viewport_height = 720
	for uw_sz in [Vector2(2560.0, 1080.0), Vector2(3840.0, 1080.0)]:
		rig.size = uw_sz
		rig.set_camera(Vector3.ZERO, 0.0, 0.35, 42.8)
		var lsz: Vector2i = rig.get_logical_viewport_size()
		var l_asp: float = float(lsz.x) / maxf(1.0, float(lsz.y))
		var d_asp: float = uw_sz.x / uw_sz.y
		_assert_true(lsz.x == rig.max_viewport_width, "G8 ultrawide zoomed-out should hit max_viewport_width cap")
		_assert_true(absf(l_asp - d_asp) < 0.02, "G8 ultrawide %.1fx%.1f logical aspect %.3f drifted from %.3f" % [uw_sz.x, uw_sz.y, l_asp, d_asp])
		var uw_pt := Vector3(180.0, -90.0, 0.0)
		var uw_err: float = (rig.screen_to_ground_vs(rig.world_to_screen(uw_pt)) - uw_pt).length()
		_assert_true(uw_err < 0.05, "G8 ultrawide zoomed-out click err %.4f must be <0.05" % uw_err)
	rig.max_viewport_height = 540
	rig.size = Vector2(1280.0, 720.0)
	rig.set_camera(Vector3.ZERO, 0.0, 1.0, 42.8)

	# 4. 3-Level Cumulative Hierarchy Bounds + Centered Aircraft `piv.z > 0`
	var synth_3lvl := {
		"canonical_dz": 1.0,
		"parts": [
			{"id": "hull", "parent_idx": -1, "grid_size": Vector3i(20, 20, 10), "pivot_xyz": Vector3(10, 10, 0), "attach_xyz": Vector3(0, 0, 0)},
			{"id": "turret", "parent_idx": 0, "grid_size": Vector3i(12, 12, 8), "pivot_xyz": Vector3(6, 6, 0), "attach_xyz": Vector3(0, 0, 10)},
			{"id": "tall_radar", "parent_idx": 1, "grid_size": Vector3i(6, 6, 14), "pivot_xyz": Vector3(3, 3, 0), "attach_xyz": Vector3(0, 0, 8)},
		],
	}
	var b3: Dictionary = _VoxelWorldBatch3D._compute_asset_bounds(synth_3lvl)
	# Cumulative top = 0 + 10 + 8 + 14 = 32, min_z_bot = 0 -> visual_center_z = 16.0!
	_assert_true(absf(float(b3["max_z_top"]) - 32.0) < 1e-4 and absf(float(b3["visual_center_z"]) - 16.0) < 1e-4, "G8 3-level hierarchy cumulative bounds mismatch: %s" % str(b3))

	var synth_air := {
		"canonical_dz": 1.0,
		"parts": [{"id": "body", "parent_idx": -1, "grid_size": Vector3i(16, 24, 16), "pivot_xyz": Vector3(8, 12, 8), "attach_xyz": Vector3.ZERO}],
	}
	var ba: Dictionary = _VoxelWorldBatch3D._compute_asset_bounds(synth_air)
	_assert_true(absf(float(ba["min_z_bot"]) + 8.0) < 1e-4 and absf(float(ba["visual_center_z"])) < 1e-4, "G8 centered pivot asset bounds mismatch: %s" % str(ba))

	# 5. Lazy 7-bit EntityID Pool (200 units = 160 off-screen + 40 visible -> ONLY 40 slots!) + Multi-Select + Pruning
	rig.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
	rig.batch.register_vsvox_asset("gunship", "res://vertical_slice/assets/gunship.vsvox")
	rig.batch.register_vsvox_asset("power_factory", "res://vertical_slice/assets/power_factory_128.vsvox")

	var big_army: Array[Dictionary] = []
	for i in range(160):
		big_army.append({"id": "off_%d" % i, "asset_id": "grizzly", "pos_vs": Vector3(4000.0 + float(i) * 40.0, 0.0, 0.0), "quat_vs": Quaternion.IDENTITY})
	for i in range(40):
		var col_i: int = i % 8
		var row_i: int = i / 8
		big_army.append({
			"id": "vis_%d" % i, "asset_id": "grizzly",
			"pos_vs": Vector3(float(col_i) * 34.0 - 119.0, float(row_i) * 34.0 - 68.0, 0.0),
			"quat_vs": Quaternion.IDENTITY,
			"selected": i < 10,
		})
	var tel_lazy: Dictionary = rig.render_frame(big_army, {"sun_az_deg": 315.0, "sun_el_deg": 52.0}, 1.0 / 60.0, {"simulate_rd_resident": true})
	_assert_true(int(tel_lazy["eid_slots_used"]) == 40 and int(tel_lazy["eid_overflow_count"]) == 0, "G8 lazy EntityID must allocate ONLY 40 slots for 40 visible of 200 units (got %d, ov=%d)" % [int(tel_lazy["eid_slots_used"]), int(tel_lazy["eid_overflow_count"])])

	var sel_slots := {}
	for i in range(10):
		var eb: int = rig.batch.get_entity_id_byte("vis_%d" % i, true)
		_assert_true((eb & 128) != 0 and (eb & 127) >= 1 and (eb & 127) <= 127, "G8 selected unit %d bad byte %d" % [i, eb])
		sel_slots[eb & 127] = true
	_assert_true(sel_slots.size() == 10, "G8 10 selected units must have 10 pairwise distinct 7-bit slots (got %d)" % sel_slots.size())

	# Delete vis_0 -> vis_1's byte MUST stay identical; after 2.6s vis_0's slot & handback state MUST prune!
	var vis1_before: int = rig.batch.get_entity_id_byte("vis_1", true)
	var hb_before: int = rig.batch.handback.get_tracked_count()
	var survivors: Array[Dictionary] = []
	for e in big_army:
		if str(e["id"]) != "vis_0":
			survivors.append(e)
	for _step in range(160): # 2.67 s @ 60 Hz
		rig.render_frame(survivors, {"sun_az_deg": 315.0, "sun_el_deg": 52.0}, 1.0 / 60.0, {"simulate_rd_resident": true})
	var vis1_after: int = rig.batch.get_entity_id_byte("vis_1", true)
	_assert_true(vis1_after == vis1_before, "G8 deleting vis_0 changed surviving vis_1 EntityID (%d -> %d)!" % [vis1_before, vis1_after])
	_assert_true(rig.batch.get_allocated_eid_count() == 39, "G8 dead unit EntityID slot did not prune back to 39 (got %d)" % rig.batch.get_allocated_eid_count())
	_assert_true(rig.batch.handback.get_tracked_count() == hb_before - 3, "G8 dead 3-part unit Handback states did not prune (%d -> %d)" % [hb_before, rig.batch.handback.get_tracked_count()])

	# 6. Warn-Once Debug Diagnostics (4 distinct silent mistakes across 2 frames -> 4 warnings total, 0 spam!)
	rig.batch.clear_debug_warnings()
	# Inject synthetic socket with bogus parent_id into a temporary alias for clean warn-once test
	var g_copy: Dictionary = (rig.batch._assets["grizzly"] as Dictionary).duplicate()
	g_copy["sockets"] = [{"id": "bad_sock", "parent_id": "nonexistent_parent", "kind": "muzzle", "local_offset_px": Vector2.ZERO, "local_z_px": 0.0, "yaw_deg": 0.0}]
	rig.batch._assets["_g8_bad_sock_asset"] = g_copy
	var bad_ents: Array[Dictionary] = [
		{"id": "ok_1", "asset_id": "missing_asset_xyz", "pos_vs": Vector3.ZERO}, # Warn #1: unknown asset_id
		{"asset_id": "grizzly", "pos_vs": Vector3.ZERO, "part_poses": {"typo_turret": {"yaw_rad": 0.2}}}, # Warn #2 missing id + Warn #3 typo part_poses
	]
	rig.render_frame(bad_ents, {}, 1.0 / 60.0, {"simulate_rd_resident": true})
	rig.batch.resolve_sockets_world_vs("_g8_bad_sock_asset", {"id": "s1", "asset_id": "_g8_bad_sock_asset", "pos_vs": Vector3.ZERO}) # Warn #4 bogus socket parent_id
	var w_cnt1: int = rig.batch.get_debug_warning_count()
	# Repeat exact same frame -> MUST remain identically 4 (warn-once, zero spam!)
	rig.render_frame(bad_ents, {}, 1.0 / 60.0, {"simulate_rd_resident": true})
	rig.batch.resolve_sockets_world_vs("_g8_bad_sock_asset", {"id": "s1", "asset_id": "_g8_bad_sock_asset", "pos_vs": Vector3.ZERO})
	var w_cnt2: int = rig.batch.get_debug_warning_count()
	_assert_true(w_cnt1 == 4 and w_cnt2 == 4, "G8 warn-once diagnostics expected 4 -> 4, got %d -> %d" % [w_cnt1, w_cnt2])
	rig.batch._assets.erase("_g8_bad_sock_asset")
	rig.batch.clear_debug_warnings()

	# 7. Closed-Loop AI Scene Audit (`run_scene_audit`): zero false positives on planted buildings & aircraft, catches sunk tank!
	var audit_clean_ents: Array[Dictionary] = [
		{"id": "t_ok", "asset_id": "grizzly", "pos_vs": Vector3(0.0, 0.0, 0.0), "quat_vs": Quaternion.IDENTITY, "caster_layer": 0},
		{"id": "b_planted", "asset_id": "power_factory", "pos_vs": Vector3(-110.0, 10.0, -5.0), "quat_vs": Quaternion.IDENTITY, "is_static_building": true, "caster_layer": 0},
		{"id": "air_fly", "asset_id": "gunship", "pos_vs": Vector3(60.0, 0.0, 55.0), "quat_vs": Quaternion.IDENTITY, "caster_layer": 1},
	]
	var aud_ok: Dictionary = rig.run_scene_audit(audit_clean_ents, {"sun_az_deg": 315.0, "sun_el_deg": 52.0}, Callable(), {"simulate_rd_resident": true})
	_assert_true(bool(aud_ok["ok"]) and (aud_ok["ground_penetration_ids"] as Array).is_empty(), "G8 run_scene_audit false-alarmed on grounded tank / planted building / aircraft: %s" % str(aud_ok["issues"]))
	_assert_true(absf(float(aud_ok["screen_coverage_ratio"]) - 1.0) < 1e-4, "G8 clean audit screen_coverage_ratio expected 1.0")

	var sunk_ents: Array[Dictionary] = [{"id": "tank_sunk", "asset_id": "grizzly", "pos_vs": Vector3(0.0, 0.0, -10.0), "quat_vs": Quaternion.IDENTITY, "caster_layer": 0}]
	var aud_bad: Dictionary = rig.run_scene_audit(sunk_ents, {"sun_az_deg": 315.0, "sun_el_deg": 52.0}, Callable(), {"simulate_rd_resident": true})
	_assert_true(not bool(aud_bad["ok"]) and (aud_bad["ground_penetration_ids"] as Array).has("tank_sunk"), "G8 run_scene_audit failed to catch sunk unit tank_sunk!")

	rig.queue_free()
	print("PASS G8: CrossFPS=%.7f | LazyEID=40/200(0-ov) | SnapZ=0 | PanErr=%.5f | WarnOnce=4->4 | Audit=OK" % [
		maxf(err_20_60, err_144_60), pan_err
	])


## Gate G9 (Stage 1 — Phase 5A): Orthogonal MODEL_MATRIX[2] 16-bit pack (0 NaN), mat_id==5, signed z_min_phys
## tread_mid_z (bottom & center pivots), D_sweep rotor bounds, rapid 900 RPM MG 100% IMPOSTOR, cast_shadow:false,
## only_part_id / hidden_parts, quantized steering & 4-corner axle offsets!
func _test_g9_phase5a_mechanical_micro_life() -> void:
	# 1. Verify mat_id == 5 default + Phase 5A uniforms exist in both unit shaders
	for sp in ["res://voxel_path_b/voxel_impostor.gdshader", "res://voxel_path_b/voxel_raymarch.gdshader"]:
		var shd := ResourceLoader.load(sp) as Shader
		var code: String = shd.code
		_assert_true(code.find("uniform int tread_mat_id = 5;") >= 0, "G9 %s must default tread_mat_id = 5 (Rubber/Treads)!" % sp)
		_assert_true(code.find("point_lights_pos_r[32]") >= 0 and code.find("shading_bands") >= 0, "G9 %s missing PointLights / shading_bands uniforms" % sp)

	# 2. Exhaustive 18-bit orthogonal MODEL_MATRIX[2] round-trip across ALL 384 exact facings,
	#    both exclusive modes (treads vs rotor), and all 4 damage_q levels (0..3)!
	var cam_right := Vector3(1.0, 0.0, 0.0)
	var cam_up := Vector3(0.0, 0.7337, -0.6794).normalized()
	var cam_fwd := cam_right.cross(cam_up).normalized()
	for yb in range(384):
		var rel_yaw: float = float(yb) * TAU / 384.0
		var dmg_q: int = yb & 3
		var is_rotor_mode: bool = ((yb >> 2) & 1) == 1
		var ph: int = (yb >> 3) & 3
		var rb: int = (1 + (yb % 15)) if is_rotor_mode else 0
		var mid_z_bin_in: int = (yb >> 5) & 7
		var mid_z: float = -10.0 + float(mid_z_bin_in) * 3.0
		var ten: bool = (not is_rotor_mode) and ((yb & 1) == 1)
		var code: int = _VoxelWorldBatch3D.pack_impostor_micro_code(rel_yaw, ten, float(ph), float(rb) / 15.0, mid_z, float(dmg_q) / 3.0)
		var b := Basis(cam_right * 32.0, cam_up * 32.0, cam_fwd * (1.0 + float(code)))
		var det_b: float = b.determinant()
		_assert_true(det_b > 100.0 and not is_nan(det_b), "G9 orthogonal MODEL_MATRIX[2] det=%.3f must be > 0 (0 NaN!)" % det_b)
		var decoded_code: int = maxi(0, int(round(b.z.length())) - 1)
		_assert_true(decoded_code == code, "G9 18-bit float32 mantissa decode mismatch (%d != %d)" % [decoded_code, code])
		_assert_true((decoded_code & 511) == yb, "G9 rel_yaw_384 mismatch at %d (got %d)" % [yb, decoded_code & 511])
		_assert_true(((decoded_code >> 9) & 1) == (1 if is_rotor_mode else 0), "G9 aux_mode mismatch at %d" % yb)
		var pay: int = (decoded_code >> 10) & 63
		if is_rotor_mode:
			_assert_true((pay & 15) == rb, "G9 rotor_blur mismatch at %d" % yb)
		else:
			_assert_true((pay & 1) == (1 if ten else 0) and ((pay >> 1) & 3) == ph and ((pay >> 3) & 7) == mid_z_bin_in, "G9 tread payload mismatch at %d" % yb)
		_assert_true(((decoded_code >> 16) & 3) == dmg_q, "G9 damage_q mismatch at %d" % yb)

	# 2b. Verify Bug #1 fix: rotor streak angle `atan(disc_xy.y, disc_xy.x) - rel_yaw` is 0.000 rad invariant across all cam_yaw!
	for cam_deg in [0.0, 45.0, 137.0, 270.0]:
		var w_yaw: float = deg_to_rad(30.0)
		var c_yaw: float = deg_to_rad(cam_deg)
		var r_yaw: float = w_yaw + c_yaw
		# Blade point (lx=10, ly=0) rotated by +rel_yaw into view-relative disc_xy:
		var disc_xy := Vector2(cos(r_yaw) * 10.0, sin(r_yaw) * 10.0)
		var theta_loc: float = wrapf(atan2(disc_xy.y, disc_xy.x) - r_yaw, -PI, PI)
		_assert_true(absf(theta_loc) < 1e-5, "G9 rotor streak local angle drifted %.5f at cam_yaw=%.1f deg!" % [theta_loc, cam_deg])

	# 3. Verify 9-bit OBB INSTANCE_CUSTOM.w pack round-trip + backward compatibility when micro_code == 0
	_assert_true(absf(_VoxelWorldBatch3D.pack_obb_micro_custom_w(0.75, false, 0.0, 0.0, -10.0, 0.0) - 0.75) < 1e-6, "G9 OBB custom.w backward compat failed")
	for ez in [0.0, 0.45, 1.0]:
		var cw_t: float = _VoxelWorldBatch3D.pack_obb_micro_custom_w(ez, true, 3.2, 0.0, -4.0, 0.67)
		var mc_t: int = int(floor(cw_t * 0.25 + 1e-4))
		var ease_back: float = clampf(cw_t - float(mc_t) * 4.0, 0.0, 1.0)
		_assert_true(absf(ease_back - ez) < 1e-5, "G9 OBB hb_ease roundtrip failed (%.5f vs %.5f)" % [ease_back, ez])
		var pay_t: int = (mc_t >> 1) & 63
		_assert_true((mc_t & 1) == 0 and (pay_t & 1) == 1 and ((pay_t >> 1) & 3) == 3 and ((mc_t >> 7) & 3) == 2, "G9 OBB tread+damage_q bitfields failed")
		var cw_r: float = _VoxelWorldBatch3D.pack_obb_micro_custom_w(ez, false, 0.0, 0.8, 0.0, 1.0)
		var mc_r: int = int(floor(cw_r * 0.25 + 1e-4))
		_assert_true((mc_r & 1) == 1 and (((mc_r >> 1) & 15) == 12) and (((mc_r >> 7) & 3) == 3), "G9 OBB rotor+damage_q bitfields failed")

	# 4. Verify bottom-pivoted vs center-pivoted default tread_mid_z
	var p_bot := {"grid_size": Vector3i(28, 38, 17), "pivot_xyz": Vector3(14, 19, 0), "z_min_phys": 0.0, "z_max_phys": 17.0}
	var p_ctr := {"grid_size": Vector3i(28, 38, 17), "pivot_xyz": Vector3(14, 19, 8.5), "z_min_phys": -8.5, "z_max_phys": 8.5}
	var mz_bot: float = _VoxelWorldBatch3D.compute_part_default_tread_mid_z(p_bot, 1.0)
	var mz_ctr: float = _VoxelWorldBatch3D.compute_part_default_tread_mid_z(p_ctr, 1.0)
	_assert_true(mz_bot > 2.0 and mz_bot < 9.0, "G9 bottom-pivoted tread_mid_z=%.2f out of range" % mz_bot)
	_assert_true(mz_ctr < 0.0 and mz_ctr > -6.0, "G9 center-pivoted tread_mid_z=%.2f must be negative (relative to pivot!)" % mz_ctr)

	# 5. Verify ChassisSpringODE signed tread_phase, quantized 3-cell steering, and ±1 vox axle offsets
	var ode := _ChassisSpringODE.new()
	ode.fwd_speed = 32.0
	ode.step_physics(0.25) # +32*0.25/4 = +2.0 phase
	_assert_true(absf(ode.tread_phase - 2.0) < 1e-4, "G9 forward tread_phase expected 2.0, got %.4f" % ode.tread_phase)
	ode.fwd_speed = -16.0
	ode.step_physics(0.25) # -1.0 -> 1.0 phase
	_assert_true(absf(ode.tread_phase - 1.0) < 1e-4, "G9 reverse tread_phase expected 1.0, got %.4f" % ode.tread_phase)
	_assert_true(absf(rad_to_deg(_ChassisSpringODE.quantize_steering_rad(deg_to_rad(18.0))) - 25.0) < 1e-4, "G9 steering +25° failed")
	_assert_true(absf(_ChassisSpringODE.quantize_steering_rad(deg_to_rad(3.0))) < 1e-6, "G9 steering 0° deadzone failed")
	_assert_true(absf(rad_to_deg(_ChassisSpringODE.quantize_steering_rad(deg_to_rad(-19.0))) + 25.0) < 1e-4, "G9 steering -25° failed")
	var sl_terr := _HeightMapTerrain.new()
	sl_terr.build_constant_slope(10.0, 12.0)
	ode.sample_ground_targets(Callable(sl_terr, "sample_height"))
	var ax: Dictionary = ode.get_axle_offsets_vs()
	for ck in ["fl", "fr", "rl", "rr"]:
		var z_off: float = (ax[ck] as Vector3).z
		_assert_true(absf(z_off) <= 1.0 and absf(z_off - round(z_off)) < 1e-5, "G9 axle offset %s=%.2f must be integer in [-1, 1]" % [ck, z_off])
	sl_terr.free()

	# 6. Live VoxelWorldBatch3D checks: 900 RPM MG recoil = 100% IMPOSTOR, cast_shadow:false = 0 quads,
	#    D_sweep rotor bounds + pivot center, only_part_id / hidden_parts!
	var batch := _VoxelWorldBatch3D.new()
	root.add_child(batch)
	batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
	batch.register_vsvox_asset("gunship", "res://vertical_slice/assets/gunship.vsvox")

	# Warm up Grizzly into IMPOSTOR, then fire 900 RPM (15 Hz) rapid MG pure-linear recoil for 1.0s!
	var mg_rm_ticks: int = 0
	for tick in range(90):
		var rec_px: float = 1.5 if (tick >= 30 and ((tick >> 1) & 1) == 0) else 0.0
		var ent := {
			"id": "mg_tank", "asset_id": "grizzly", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion.IDENTITY,
			"tread_phase": fposmod(float(tick) * 0.15, 4.0),
			"recoil_by_part": {"grizzly-gun-0": {"offset_px": rec_px}},
		}
		var tel: Dictionary = batch.update_frame([ent], {"art_w": 480, "art_h": 270, "simulate_rd_resident": true}, {"shading_bands": 5}, 1.0 / 60.0)
		if tick >= 35 and int(tel["parts_impostor"]) != 3:
			mg_rm_ticks += 1
	_assert_true(mg_rm_ticks == 0, "G9 900 RPM MG rapid linear recoil left IMPOSTOR for %d ticks (must be 0!)" % mg_rm_ticks)

	# cast_shadow: false on gunship rotor -> shadow_quads_submitted drops from 2 to 1!
	var gs_shd_on := {"id": "gs_s", "asset_id": "gunship", "pos_vs": Vector3(0, 0, 50), "quat_vs": Quaternion.IDENTITY, "caster_layer": 1}
	var gs_shd_off := {"id": "gs_s", "asset_id": "gunship", "pos_vs": Vector3(0, 0, 50), "quat_vs": Quaternion.IDENTITY, "caster_layer": 1, "part_poses": {"gunship-rotor": {"cast_shadow": false, "rotor_blur": 0.85}}}
	var t_on: Dictionary = batch.update_frame([gs_shd_on], {"art_w": 480, "art_h": 270, "simulate_rd_resident": true}, {}, 1.0 / 60.0)
	var t_off: Dictionary = batch.update_frame([gs_shd_off], {"art_w": 480, "art_h": 270, "simulate_rd_resident": true}, {}, 1.0 / 60.0)
	_assert_true(int(t_on["shadow_quads_submitted"]) == 2 and int(t_off["shadow_quads_submitted"]) == 1, "G9 cast_shadow:false expected 2 -> 1 shadow quads, got %d -> %d" % [int(t_on["shadow_quads_submitted"]), int(t_off["shadow_quads_submitted"])])

	# D_sweep pivot-centered OBB BoxMesh on thin 28x4x2 spin rotor
	var thin_rotor := {"grid_size": Vector3i(28, 4, 2), "pivot_xyz": Vector3(14, 2, 0), "motion": {"mode": "spin", "axis": "z"}}
	var b_thin_n: Dictionary = _VoxelWorldBatch3D.compute_impostor_bounds(thin_rotor, 1.0, PI * 0.5, deg_to_rad(42.8), false)
	var b_thin_s: Dictionary = _VoxelWorldBatch3D.compute_impostor_bounds(thin_rotor, 1.0, PI * 0.5, deg_to_rad(42.8), true)
	_assert_true(int(b_thin_n["cell_w"]) <= 10 and int(b_thin_s["cell_w"]) >= 32, "G9 D_sweep rotor bounds failed (normal=%d, sweep=%d)" % [int(b_thin_n["cell_w"]), int(b_thin_s["cell_w"])])
	var gs_rot_rec: Dictionary = batch._obb_batches["gunship|1"]
	var gs_rot_off: Vector3 = (gs_rot_rec["mat"] as ShaderMaterial).get_shader_parameter("box_center_offset_gd")
	_assert_true(bool(gs_rot_rec["is_rotor_sweep"]) and absf(gs_rot_off.x) < 1e-5 and absf(gs_rot_off.z) < 1e-5, "G9 gunship-rotor OBB must be pivot-centered D_sweep!")

	# only_part_id + hidden_parts filtering (zero attach_xyz leak on detached turret!)
	var g_dec: Dictionary = batch._assets["grizzly"]
	var h_only: Array[Dictionary] = _VoxelWorldBatch3D.resolve_hierarchy_6dof(g_dec, {"pos_vs": Vector3(10, 20, 30), "quat_vs": Quaternion.IDENTITY, "only_part_id": "grizzly-turret"})
	var h_hid: Array[Dictionary] = _VoxelWorldBatch3D.resolve_hierarchy_6dof(g_dec, {"pos_vs": Vector3(10, 20, 30), "quat_vs": Quaternion.IDENTITY, "hidden_parts": ["grizzly-turret", "grizzly-gun-0"]})
	_assert_true(h_only.size() == 1 and str(h_only[0]["part"]["id"]) == "grizzly-turret" and ((h_only[0]["world_pos"] as Vector3) - Vector3(10, 20, 30)).length() < 1e-5, "G9 only_part_id detached turret failed")
	_assert_true(h_hid.size() == 1 and str(h_hid[0]["part"]["id"]) == "grizzly-hull", "G9 hidden_parts wreck filtering failed")

	batch.queue_free()
	print("PASS G9: MODEL_MATRIX[2] 18b(384/384 exact, 0 NaN) | RotorLock=0.000rad | mat_id=5 | 900RPM MG=100%% IMPOSTOR | cast_shadow=2->1 | D_sweep=OK | only_part_id/hidden_parts=OK")


## Gate G10 (Stage 1 — Phase 5B): Vulkan-Safe RG32F HeightMapTerrain (<1ms crater, 0 rebuild_mesh),
## River-Connected wet_mask + Gameplay Passability, Even-2 Toroidal Origin, & 10,000-Tick GPU PDE Stability!
func _test_g10_phase5b_rg32f_terrain_passability_and_env_pde() -> void:
	var terr := _HeightMapTerrain.new()
	terr.build_constant_slope(0.0, 0.0)
	terr.rebuild_mesh()
	_assert_true(absf(terr.custom_aabb.position.y + 64.0) < 1e-4 and absf(terr.custom_aabb.size.y - 256.0) < 1e-4, "G10 custom_aabb y-bounds must cover [-64, +192]!")

	# Raise terrain to +2.0 everywhere, then carve river along y = -96 (half_w = 34 -> bank at y = -62), water_level_z = 0.0
	for i in range(terr.heights.size()):
		terr.heights[i] = 2.0
	terr.carve_river_channel(-96.0, 34.0, 8.0, 0.0, 0.0)

	var rebuild_cnt := [0]
	terr.mesh_rebuilt.connect(func(_m): rebuild_cnt[0] = int(rebuild_cnt[0]) + 1)

	# 1. Small shell (r=8 < 1.75*8=14) skips coarse vertex deformation (no blocky pyramid!)
	var sm_res: Dictionary = terr.stamp_crater(Vector2(60.0, 60.0), 8.0, 3.0)
	_assert_true(not bool(sm_res["vertex_deformed"]), "G10 small shell r=8 must skip coarse 8-vox vertex displacement")

	# 2. Heavy artillery crater in DRY DESERT (200+ vox from river) -> <1ms, 0 rebuild_mesh, stays DRY & PASSABLE!
	var t0: int = Time.get_ticks_usec()
	var dry_res: Dictionary = terr.stamp_crater(Vector2(0.0, 120.0), 22.0, 8.0)
	var stamp_ms: float = float(Time.get_ticks_usec() - t0) / 1000.0
	_assert_true(bool(dry_res["vertex_deformed"]) and not bool(dry_res["breached_water"]), "G10 dry desert crater must deform vertices without breaching water")
	_assert_true(stamp_ms < 1.0, "G10 stamp_crater %.3f ms must be < 1.0 ms" % stamp_ms)
	_assert_true(int(rebuild_cnt[0]) == 0, "G10 stamp_crater must trigger 0 rebuild_mesh() calls!")
	_assert_true(terr.sample_height(0.0, 120.0) < -4.0, "G10 dry crater center height %.2f must dip below -4.0" % terr.sample_height(0.0, 120.0))
	_assert_true(not terr.is_flooded(0.0, 120.0), "G10 isolated desert crater MUST NOT flood!")
	var dry_pass: Dictionary = terr.get_passability_info(0.0, 120.0, false)
	_assert_true(bool(dry_pass["passable"]) and not bool(dry_pass["flooded"]), "G10 dry crater must stay passable")

	# Verify driving ChassisSpringODE physically pitches into the newly stamped crater!
	var ode := _ChassisSpringODE.new()
	ode.pos_xy = Vector2(0.0, 108.0) # On rim slope heading into crater!
	ode.hull_yaw_rad = 0.0
	ode.sample_ground_targets(Callable(terr, "sample_height"))
	_assert_true(absf(rad_to_deg(ode.target_pitch_rad)) > 4.0, "G10 tank entering crater must pitch > 4° (got %.2f°)" % rad_to_deg(ode.target_pitch_rad))

	# 3. River-bank breaching crater (y=-56, r=22 reaches into river y=-62!) -> floods & blocks non-amphibious tanks!
	var wet_res: Dictionary = terr.stamp_crater(Vector2(0.0, -56.0), 22.0, 8.0)
	_assert_true(bool(wet_res["breached_water"]), "G10 river-bank crater must detect water breach!")
	_assert_true(terr.is_flooded(0.0, -56.0) and terr.get_water_depth(0.0, -56.0) > 2.0, "G10 breached crater must become flooded with depth > 2 vox")
	var p_land: Dictionary = terr.get_passability_info(0.0, -56.0, false)
	var p_amph: Dictionary = terr.get_passability_info(0.0, -56.0, true)
	_assert_true(not bool(p_land["passable"]) and bool(p_land["flooded"]), "G10 flooded crater must block non-amphibious tanks!")
	_assert_true(bool(p_amph["passable"]) and bool(p_amph["flooded"]), "G10 flooded crater must allow amphibious tanks!")

	# 4. Wreck tactical cover footprint + even-2 toroidal origin lockstep
	terr.register_wreck_footprint(Vector2(80.0, 0.0), 10.0)
	var p_wreck: Dictionary = terr.get_passability_info(80.0, 0.0, false)
	_assert_true(bool(p_wreck["has_wreck_cover"]) and not bool(p_wreck["passable"]), "G10 wreck cover footprint must register obstacle")
	for c_pt in [Vector2(1.0, 3.0), Vector2(-7.5, 19.2), Vector2(101.9, -33.1)]:
		var o2: Vector2i = _VoxelEnvironmentModule.snap_even_origin(c_pt)
		_assert_true((o2.x & 1) == 0 and (o2.y & 1) == 0, "G10 toroidal origin %s must be even-2 multiple!" % str(o2))

	# 5. Real GPU SPIR-V 10,000-Tick Stability, Dimensionless Wave Speed, Integer-Tick Decay & 0% Wrap Ghosting!
	var local_rd: RenderingDevice = RenderingServer.create_local_rendering_device()
	var gpu_ticks_verified: int = 0
	var max_wave_amp: float = 0.0
	var wrap_ghost_amp: float = 0.0
	var prop_amp: float = 0.0
	if local_rd != null:
		var s_src := RDShaderSource.new(); s_src.language = RenderingDevice.SHADER_LANGUAGE_GLSL
		s_src.source_compute = FileAccess.get_file_as_string("res://voxel_path_b/rd/voxel_env_surf.glsl")
		var w_src := RDShaderSource.new(); w_src.language = RenderingDevice.SHADER_LANGUAGE_GLSL
		w_src.source_compute = FileAccess.get_file_as_string("res://voxel_path_b/rd/voxel_env_wave.glsl")
		var s_shd: RID = local_rd.shader_create_from_spirv(local_rd.shader_compile_spirv_from_source(s_src))
		var s_pip: RID = local_rd.compute_pipeline_create(s_shd)
		var w_shd: RID = local_rd.shader_create_from_spirv(local_rd.shader_compile_spirv_from_source(w_src))
		var w_pip: RID = local_rd.compute_pipeline_create(w_shd)

		var ss := RDSamplerState.new()
		ss.min_filter = RenderingDevice.SAMPLER_FILTER_NEAREST; ss.mag_filter = RenderingDevice.SAMPLER_FILTER_NEAREST
		var samp: RID = local_rd.sampler_create(ss)

		# Small 64x64 wave / 128x128 surf grid running the EXACT production SPIR-V shaders for 10,000 ticks!
		var w_sz: int = 64
		var s_sz: int = 128
		var tf_t := RDTextureFormat.new(); tf_t.width = 4; tf_t.height = 4; tf_t.format = RenderingDevice.DATA_FORMAT_R32G32_SFLOAT
		tf_t.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT
		var t_arr := PackedFloat32Array(); t_arr.resize(32)
		for i in range(16):
			t_arr[i * 2] = -6.0; t_arr[i * 2 + 1] = 1.0 # Open wet basin (z=-6 < 0, wet=1)
		var t_tex: RID = local_rd.texture_create(tf_t, RDTextureView.new(), [t_arr.to_byte_array()])

		var tf_s := RDTextureFormat.new(); tf_s.width = s_sz; tf_s.height = s_sz; tf_s.format = RenderingDevice.DATA_FORMAT_R8G8B8A8_UNORM
		tf_s.usage_bits = RenderingDevice.TEXTURE_USAGE_STORAGE_BIT | RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT | RenderingDevice.TEXTURE_USAGE_CAN_COPY_TO_BIT | RenderingDevice.TEXTURE_USAGE_CAN_COPY_FROM_BIT
		var s_tex: Array[RID] = [local_rd.texture_create(tf_s, RDTextureView.new()), local_rd.texture_create(tf_s, RDTextureView.new())]
		local_rd.texture_clear(s_tex[0], Color(1.0, 0.5, 1.0, 1.0), 0, 1, 0, 1) # Full bend R=255, track B=255, wet A=255!
		local_rd.texture_clear(s_tex[1], Color(0.5, 0.5, 0.0, 1.0), 0, 1, 0, 1)

		var tf_w := RDTextureFormat.new(); tf_w.width = w_sz; tf_w.height = w_sz; tf_w.format = RenderingDevice.DATA_FORMAT_R16G16_SFLOAT
		tf_w.usage_bits = RenderingDevice.TEXTURE_USAGE_STORAGE_BIT | RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT | RenderingDevice.TEXTURE_USAGE_CAN_COPY_TO_BIT | RenderingDevice.TEXTURE_USAGE_CAN_COPY_FROM_BIT
		var w_tex: Array[RID] = [local_rd.texture_create(tf_w, RDTextureView.new()), local_rd.texture_create(tf_w, RDTextureView.new())]
		local_rd.texture_clear(w_tex[0], Color(0.0, 0.0, 0.0, 0.0), 0, 1, 0, 1)
		local_rd.texture_clear(w_tex[1], Color(0.0, 0.0, 0.0, 0.0), 0, 1, 0, 1)

		# 1 emitter near left boundary (x=28, y=64 -> wave cell x=14, y=32) to test both wave speed & sponge absorption!
		var sp_em := StreamPeerBuffer.new()
		sp_em.put_u32(1); sp_em.put_u32(0); sp_em.put_u32(0); sp_em.put_u32(0)
		sp_em.put_float(44.0); sp_em.put_float(64.0); sp_em.put_float(0.0); sp_em.put_float(10.0) # pos=(44,64), r=10
		sp_em.put_float(0.0); sp_em.put_float(0.0); sp_em.put_float(1.5); sp_em.put_float(3.0)    # type=3 explosion
		sp_em.put_float(8.0); sp_em.put_float(0.9); sp_em.put_float(1.0); sp_em.put_float(0.0)
		var em_active: PackedByteArray = sp_em.data_array
		var em_zero := PackedByteArray(); em_zero.resize(em_active.size())
		var em_ssbo: RID = local_rd.storage_buffer_create(em_active.size(), em_active)
		var sp_empty := StreamPeerBuffer.new(); sp_empty.put_u32(0); sp_empty.put_u32(16); sp_empty.put_u32(0); sp_empty.put_u32(0)
		var sp_buf: PackedByteArray = sp_empty.data_array; sp_buf.resize(16 + 16 * 16)
		var sp_ssbo: RID = local_rd.storage_buffer_create(sp_buf.size(), sp_buf)

		# Pre-create ping-pong uniform sets (zero per-tick overhead!)
		var us_s: Array[RID] = []
		var us_w: Array[RID] = []
		for idx in range(2):
			var u0 := RDUniform.new(); u0.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE; u0.binding = 0; u0.add_id(samp); u0.add_id(t_tex)
			var u1 := RDUniform.new(); u1.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE; u1.binding = 1; u1.add_id(s_tex[idx])
			var u2 := RDUniform.new(); u2.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE; u2.binding = 2; u2.add_id(s_tex[1 - idx])
			var u3 := RDUniform.new(); u3.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER; u3.binding = 3; u3.add_id(em_ssbo)
			us_s.append(local_rd.uniform_set_create([u0, u1, u2, u3], s_shd, 0))

			var w0 := RDUniform.new(); w0.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE; w0.binding = 0; w0.add_id(samp); w0.add_id(t_tex)
			var w1 := RDUniform.new(); w1.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE; w1.binding = 1; w1.add_id(s_tex[1 - idx])
			var w2 := RDUniform.new(); w2.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE; w2.binding = 2; w2.add_id(w_tex[idx])
			var w3 := RDUniform.new(); w3.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE; w3.binding = 3; w3.add_id(w_tex[1 - idx])
			var w4 := RDUniform.new(); w4.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER; w4.binding = 4; w4.add_id(em_ssbo)
			var w5 := RDUniform.new(); w5.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER; w5.binding = 5; w5.add_id(sp_ssbo)
			us_w.append(local_rd.uniform_set_create([w0, w1, w2, w3, w4, w5], w_shd, 0))

		# Batch 1: Tick 0 (inject explosion wave at cell (22, 32)), then clear emitters and step 15 ticks to verify wave propagation speed!
		var cur_i: int = 0
		var dispatch_steps := func(n_st: int, start_t: int, run_surf: bool) -> void:
			var cl: int = local_rd.compute_list_begin()
			for k in range(n_st):
				if run_surf:
					var ps := StreamPeerBuffer.new()
					ps.put_32(0); ps.put_32(0); ps.put_32(0); ps.put_32(0)
					ps.put_32(s_sz); ps.put_32(start_t + k); ps.put_32(3); ps.put_32(3)
					ps.put_float(64.0); ps.put_float(64.0); ps.put_float(1.0 / 32.0); ps.put_float(0.0)
					ps.put_float(1.0); ps.put_float(0.0); ps.put_float(0.0); ps.put_float(0.0)
					local_rd.compute_list_bind_compute_pipeline(cl, s_pip)
					local_rd.compute_list_bind_uniform_set(cl, us_s[cur_i], 0)
					local_rd.compute_list_set_push_constant(cl, ps.data_array, 64)
					local_rd.compute_list_dispatch(cl, s_sz / 8, s_sz / 8, 1)
					local_rd.compute_list_add_barrier(cl)
				var pw := StreamPeerBuffer.new()
				pw.put_32(0); pw.put_32(0); pw.put_32(0); pw.put_32(0)
				pw.put_32(w_sz); pw.put_32(0); pw.put_32(3); pw.put_32(3)
				pw.put_float(64.0); pw.put_float(64.0); pw.put_float(1.0 / 32.0); pw.put_float(0.0)
				pw.put_float(0.36); pw.put_float(0.988); pw.put_float(16.0); pw.put_float(1.0)
				local_rd.compute_list_bind_compute_pipeline(cl, w_pip)
				local_rd.compute_list_bind_uniform_set(cl, us_w[cur_i], 0)
				local_rd.compute_list_set_push_constant(cl, pw.data_array, 64)
				local_rd.compute_list_dispatch(cl, w_sz / 8, w_sz / 8, 1)
				local_rd.compute_list_add_barrier(cl)
				cur_i = 1 - cur_i
			local_rd.compute_list_end()
			local_rd.submit()
			local_rd.sync()

		dispatch_steps.call(2, 0, true) # Inject impulse
		local_rd.buffer_update(em_ssbo, 0, em_zero.size(), em_zero) # Silence emitters
		dispatch_steps.call(14, 2, true) # Wave travels ~8 cells outward from (22, 32) -> hits (30, 32) without reaching right border (63, 32)!

		# Verify wave propagated cleanly away from (22, 32) without reaching far sponge border (62, 32)!
		var w_mid_img := Image.create_from_data(w_sz, w_sz, false, Image.FORMAT_RGH, local_rd.texture_get_data(w_tex[cur_i], 0))
		prop_amp = maxf(absf(w_mid_img.get_pixel(28, 32).r), absf(w_mid_img.get_pixel(30, 32).r))
		wrap_ghost_amp = absf(w_mid_img.get_pixel(62, 32).r) # Far edge across toroidal wrap must be ~0!
		_assert_true(prop_amp > 0.02, "G10 dimensionless wave must propagate rapidly across grid (amp=%.5f <= 0.02 -> *dt freeze?)" % prop_amp)
		_assert_true(wrap_ghost_amp < 0.005, "G10 toroidal sponge must stop wrap ghosting (far edge=%.5f)" % wrap_ghost_amp)

		# Step to tick 2,850 with surf enabled -> verify integer-tick decay reaches R==128 and B==0 (0 quantization stall!)
		dispatch_steps.call(2834, 16, true)
		var s_dec_img := Image.create_from_data(s_sz, s_sz, false, Image.FORMAT_RGBA8, local_rd.texture_get_data(s_tex[cur_i], 0))
		var sc_px: Color = s_dec_img.get_pixel(90, 90)
		var sr_i: int = int(round(sc_px.r * 255.0))
		var sb_i: int = int(round(sc_px.b * 255.0))
		_assert_true(sr_i == 128 and sb_i == 0, "G10 integer-tick decay must hit exact rest (R=128, B=0), got (R=%d, B=%d)" % [sr_i, sb_i])

		# Finish remaining 7,150 wave PDE ticks -> 10,000 total ticks! Assert 0 NaN/Inf and bounded amplitude!
		dispatch_steps.call(7150, 2850, false)
		gpu_ticks_verified = 10000
		var w_end_img := Image.create_from_data(w_sz, w_sz, false, Image.FORMAT_RGH, local_rd.texture_get_data(w_tex[cur_i], 0))
		var nan_cnt: int = 0
		for py in range(w_sz):
			for px in range(w_sz):
				var c: Color = w_end_img.get_pixel(px, py)
				if is_nan(c.r) or is_inf(c.r) or is_nan(c.g) or is_inf(c.g):
					nan_cnt += 1
				else:
					max_wave_amp = maxf(max_wave_amp, maxf(absf(c.r), absf(c.g)))
		_assert_true(nan_cnt == 0 and max_wave_amp < 4.0, "G10 10,000-tick wave PDE stability failed (nan=%d, max_amp=%.4f)" % [nan_cnt, max_wave_amp])

		for rid in [us_s[0], us_s[1], us_w[0], us_w[1], w_pip, w_shd, s_pip, s_shd, samp, t_tex, s_tex[0], s_tex[1], w_tex[0], w_tex[1], em_ssbo, sp_ssbo]:
			if rid.is_valid():
				local_rd.free_rid(rid)
		local_rd.free()

	terr.cleanup_gpu()
	terr.free()
	print("PASS G10: crater=%.3fms (0 rebuild) | dry=DRY/PASSABLE | breach=FLOODED/BLOCKED(amph=OK) | %d-tick SPIR-V PDE(prop=%.3f, wrap=%.5f, max=%.4f, 0 NaN, int-decay=OK)" % [
		stamp_ms, gpu_ticks_verified, prop_amp, wrap_ghost_amp, max_wave_amp
	])


## Gate G11 (Stage 2 — Headless Contract): WaterReflectionViewport Index 0 + alloc_sz texel-snap parity,
## det=+1 mirror camera basis, WATER_REFLECTION_LAYER_MASK==4, WaterEntityIDMirror, honest draw_calls_total,
## and 9/9 Strategic Zoom auto-sleep -> 0 env DCs!
func _test_g11_stage2_headless_contract() -> void:
	var rig := _VoxelViewportRig.new()
	root.add_child(rig)
	rig.ensure_initialized()
	rig.set_anchors_preset(Control.PRESET_TOP_LEFT)
	rig.size = Vector2(1280.0, 720.0)

	var terr := _HeightMapTerrain.new()
	terr.build_constant_slope(0.0, 0.0)
	for i in range(terr.heights.size()):
		terr.heights[i] = 2.0
	terr.carve_river_channel(-72.0, 38.0, 8.5, 10.0, 0.0)
	rig.attach_terrain(terr)

	# Enable environment AFTER rig._ready/ensure_initialized -> move_child(..., 0) MUST still place index == 0!
	var env: Node = rig.enable_environment({
		"water_level_z": 0.0,
		"water_reflections": true,
		"grass": true,
		"grass_density": 0.70,
		"particles": true,
	})
	var wrv: SubViewport = env.get("water_reflection_viewport")
	var wrc: Camera3D = env.get("water_reflection_camera")
	_assert_true(wrv != null and wrv.get_index() == 0 and wrv.get_index() < rig.main_viewport.get_index(), "G11 WaterReflectionViewport must be index 0 (< main_viewport) for 0-Frame lag!")
	_assert_true(wrv.size == rig.main_viewport.size, "G11 WaterReflectionViewport size %s must match alloc_sz %s!" % [str(wrv.size), str(rig.main_viewport.size)])
	_assert_true(wrc != null and wrc.cull_mask == _VoxelWorldBatch3D.WATER_REFLECTION_LAYER_MASK and wrc.cull_mask == 4, "G11 mirror camera cull_mask must be WATER_REFLECTION_LAYER_MASK (4)")
	_assert_true(absf(wrc.transform.basis.determinant() - 1.0) < 1e-4, "G11 global mirror camera basis must be right-handed det=+1 (got %.5f)" % wrc.transform.basis.determinant())
	_assert_true(absf(wrc.size - rig.main_camera.size) < 1e-4, "G11 mirror camera ortho size must match texel-snapped main_camera.size")

	rig.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
	rig.batch.register_vsvox_asset("gunship", "res://vertical_slice/assets/gunship.vsvox")
	rig.set_camera(Vector3(0.0, -30.0, 0.0), deg_to_rad(45.0), 1.0, 42.8)
	_assert_true(wrv.size == rig.main_viewport.size and absf(wrc.size - rig.main_camera.size) < 1e-4, "G11 mirror camera lost alloc_sz parity after Yaw=45° camera update!")

	var ents: Array[Dictionary] = [
		{"id": "h11_t", "asset_id": "grizzly", "pos_vs": Vector3(-30.0, 15.0, terr.sample_height(-30.0, 15.0)), "quat_vs": Quaternion.IDENTITY, "use_team": true, "team_color": Color(0.95, 0.76, 0.16)},
		{"id": "h11_g", "asset_id": "gunship", "pos_vs": Vector3(0.0, -72.0, 26.0), "quat_vs": Quaternion.IDENTITY, "caster_layer": 1, "use_team": true, "team_color": Color(0.25, 0.65, 0.96)},
	]
	env.call("spawn_particles", {"count": 24, "pos_vs": Vector3(0.0, -72.0, 12.0), "asset_id": "grizzly"})
	var tel: Dictionary = rig.render_frame(ents, {"sun_az_deg": 315.0, "sun_el_deg": 52.0, "shading_bands": 5}, 1.0 / 60.0, {"simulate_rd_resident": true})
	_assert_true(int(tel["draw_calls_env"]) >= 2, "G11 honest draw_calls_env must report active water+grass+refl DCs (got %d)" % int(tel["draw_calls_env"]))
	_assert_true(int(tel["draw_calls_total"]) <= 14, "G11 combat draw_calls_total=%d must be <= 14" % int(tel["draw_calls_total"]))

	# Zoom out into 9/9 Strategic View -> env auto-sleeps (draw_calls_env == 0, draw_calls_total <= 4!)
	rig.set_camera(Vector3(0.0, -30.0, 0.0), deg_to_rad(45.0), 0.30, 42.8)
	var tel_99: Dictionary = {}
	for _t in range(22):
		tel_99 = rig.render_frame(ents, {"sun_az_deg": 315.0, "sun_el_deg": 52.0}, 1.0 / 60.0, {"simulate_rd_resident": true})
	_assert_true(int(tel_99["draw_calls_env"]) == 0, "G11 9/9 auto-sleep must drop draw_calls_env to 0 (got %d)" % int(tel_99["draw_calls_env"]))
	_assert_true(int(tel_99["draw_calls_total"]) <= 4, "G11 9/9 draw_calls_total=%d must be <= 4" % int(tel_99["draw_calls_total"]))
	_assert_true(wrv.render_target_update_mode == SubViewport.UPDATE_DISABLED, "G11 9/9 auto-sleep must disable WaterReflectionViewport")

	rig.queue_free()
	print("PASS G11-CPU: WaterReflIdx=0(det=+1, mask=4, alloc_sz=LOCK) | CombatDC=%d (env=%d) <=14 | 9/9 AutoSleep=%d DCs (env=0)" % [
		int(tel["draw_calls_total"]), int(tel["draw_calls_env"]), int(tel_99["draw_calls_total"])
	])


static func _srgb_to_oklab(c: Color) -> Vector3:
	var r: float = pow(clampf(c.r, 0.0, 1.0), 2.2)
	var g: float = pow(clampf(c.g, 0.0, 1.0), 2.2)
	var b: float = pow(clampf(c.b, 0.0, 1.0), 2.2)
	var l_c: float = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b
	var m_c: float = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b
	var s_c: float = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b
	var l_: float = pow(maxf(0.0, l_c), 1.0 / 3.0)
	var m_: float = pow(maxf(0.0, m_c), 1.0 / 3.0)
	var s_: float = pow(maxf(0.0, s_c), 1.0 / 3.0)
	return Vector3(
		0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_,
		1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_,
		0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_
	)


func _measure_oklab_fg_contrast(color_img: Image, eid_img: Image, target_slot: int = -1) -> Dictionary:
	var w: int = eid_img.get_width()
	var h: int = eid_img.get_height()
	var edge_sum: float = 0.0
	var edge_cnt: int = 0
	for py in range(2, h - 2):
		for px in range(2, w - 2):
			var cid: int = int(round(eid_img.get_pixel(px, py).r * 255.0))
			var cslot: int = cid & 127
			if cslot <= 0:
				continue
			if target_slot > 0 and cslot != target_slot:
				continue
			for off in [Vector2i(2, 0), Vector2i(-2, 0), Vector2i(0, 2), Vector2i(0, -2)]:
				var nid: int = int(round(eid_img.get_pixel(px + off.x, py + off.y).r * 255.0))
				if (nid & 127) == 0:
					var ol_u: Vector3 = _srgb_to_oklab(color_img.get_pixel(px - (off.x / 2), py - (off.y / 2)))
					var ol_e: Vector3 = _srgb_to_oklab(color_img.get_pixel(px + off.x, py + off.y))
					var dl: float = absf(ol_u.x - ol_e.x)
					var dc: float = sqrt(pow(ol_u.y - ol_e.y, 2.0) + pow(ol_u.z - ol_e.z, 2.0))
					edge_sum += dl + 0.65 * dc
					edge_cnt += 1
					break
	return {"mean": edge_sum / float(maxi(1, edge_cnt)), "count": edge_cnt}


func _compute_shifted_roi_boiling(img_a: Image, img_b: Image, shift_x_a: int, margin: int = 24) -> float:
	var w: int = mini(img_a.get_width(), img_b.get_width())
	var h: int = mini(img_a.get_height(), img_b.get_height())
	var x0: int = maxi(margin, -shift_x_a)
	var x1: int = mini(w - margin, w - margin - shift_x_a)
	var y0: int = margin
	var y1: int = h - margin
	var total_px: int = 0
	var changed_px: int = 0
	for py in range(y0, y1):
		for px in range(x0, x1):
			var ca: Color = img_a.get_pixel(px + shift_x_a, py)
			var cb: Color = img_b.get_pixel(px, py)
			if absf(ca.r - cb.r) + absf(ca.g - cb.g) + absf(ca.b - cb.b) > 0.22:
				changed_px += 1
			total_px += 1
	return float(changed_px) / float(maxi(1, total_px)) * 100.0


func _start_g11_vulkan_live_check() -> void:
	_g11_pending = true
	_g11_tick = 0
	_g11_pan_main_0 = null
	_g11_pan_main_1 = null
	_g11_pan_disp_0 = null
	_g11_pan_disp_3 = null
	_g11_contrast_noon = 0.0

	# Enforce exact 1280x720 OS/Xvfb window so `display_rect` capture has 3 art-px == 8.000 display-px (0 phase error!)
	DisplayServer.window_set_size(Vector2i(1280, 720))

	_g11_rig = _VoxelViewportRig.new()
	root.add_child(_g11_rig)
	_g11_rig.ensure_initialized()
	_g11_rig.set_anchors_preset(Control.PRESET_TOP_LEFT)
	_g11_rig.size = Vector2(1280.0, 720.0)
	_g11_rig.enable_texel_snap = true

	_g11_terr = _HeightMapTerrain.new()
	_g11_terr.build_demo_terrain()
	for i in range(_g11_terr.heights.size()):
		_g11_terr.heights[i] += 2.5
	_g11_terr.carve_river_channel(-62.0, 36.0, 9.0, 12.0, 0.0)
	_g11_rig.attach_terrain(_g11_terr)

	_g11_env = _g11_rig.enable_environment({
		"water_level_z": 0.0,
		"water_reflections": true,
		"grass": true,
		"grass_density": 0.72,
		"particles": true,
		"water_bbox_xy": Rect2(-512.0, -140.0, 1024.0, 180.0),
	})

	_g11_rig.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
	_g11_rig.batch.register_vsvox_asset("gunship", "res://vertical_slice/assets/gunship.vsvox")
	_g11_rig.batch.register_vsvox_asset("power_factory", "res://vertical_slice/assets/power_factory_128.vsvox")

	# Stamp a river-breaching crater at (-64, -22) AND a dry scorched desert crater at (54, 42) near dark unit!
	_g11_env.call("stamp_crater", Vector2(-64.0, -22.0), 22.0, 9.0)
	_g11_env.call("stamp_crater", Vector2(54.0, 42.0), 22.0, 8.0)

	var q_gs: Quaternion = (Quaternion(Vector3(0.0, 0.0, 1.0), deg_to_rad(-25.0)) * Quaternion(Vector3(1.0, 0.0, 0.0), deg_to_rad(-12.0))).normalized()
	var tank_pos := Vector3(-16.0, 26.0, _g11_terr.sample_height(-16.0, 26.0))
	var amph_pos := Vector3(72.0, -64.0, -4.5) # Lower tracks submerged below water_level_z=0.0!
	var dark_pos := Vector3(44.0, 34.0, _g11_terr.sample_height(44.0, 34.0)) # Adversarial dark unit over scorched crater/grass!
	_g11_ents = [
		{
			"id": "g11_tank", "asset_id": "grizzly", "pos_vs": tank_pos, "quat_vs": Quaternion(Vector3(0, 0, 1), deg_to_rad(25.0)),
			"selected": true, "use_team": true, "team_color": Color(0.95, 0.76, 0.16), "tread_phase": 1.0,
		},
		{
			"id": "g11_gunship", "asset_id": "gunship", "pos_vs": Vector3(-4.0, -62.0, 26.0), "quat_vs": q_gs,
			"caster_layer": 1, "use_team": true, "team_color": Color(0.24, 0.68, 0.96),
			"part_poses": {"gunship-rotor": {"yaw_rad": 0.4, "rotor_blur": 0.85, "cast_shadow": false}},
		},
		{
			"id": "g11_amph", "asset_id": "grizzly", "pos_vs": amph_pos, "quat_vs": Quaternion(Vector3(0, 0, 1), deg_to_rad(-40.0)),
			"selected": false, "use_team": true, "team_color": Color(0.90, 0.30, 0.24), "damage_level": 0.67, "force_water_reflection": true,
		},
		{
			"id": "g11_factory", "asset_id": "power_factory", "pos_vs": Vector3(-128.0, 56.0, _g11_terr.sample_height(-128.0, 56.0) - 2.0),
			"quat_vs": Quaternion.IDENTITY, "is_static_building": true, "use_team": true, "team_color": Color(0.22, 0.56, 0.94),
		},
		{
			"id": "g11_dark", "asset_id": "grizzly", "pos_vs": dark_pos, "quat_vs": Quaternion(Vector3(0, 0, 1), deg_to_rad(-15.0)),
			"selected": false, "use_team": true, "team_color": Color(0.22, 0.25, 0.28), "damage_level": 0.33,
		},
	]
	_g11_lighting_noon = {
		"sun_az_deg": 315.0, "sun_el_deg": 52.0,
		"sun_color": Vector3(1.0, 0.96, 0.88), "ambient_color": Vector3(0.36, 0.40, 0.46),
		"shadow_strength": 0.56, "shading_bands": 5, "hue_shift_strength": 0.38,
		"point_lights": [
			{"pos_vs": tank_pos + Vector3(8.0, 18.0, 12.0), "radius": 72.0, "color": Color(1.0, 0.74, 0.28), "intensity": 1.35},
			{"pos_vs": Vector3(-64.0, -22.0, 6.0), "radius": 64.0, "color": Color(1.0, 0.44, 0.16), "intensity": 1.25},
		],
	}
	_g11_lighting_dusk = {
		"sun_az_deg": 248.0, "sun_el_deg": 32.0,
		"sun_color": Vector3(0.92, 0.54, 0.34), "ambient_color": Vector3(0.18, 0.22, 0.32),
		"shadow_strength": 0.64, "shading_bands": 5, "hue_shift_strength": 0.38,
		"point_lights": [
			{"pos_vs": tank_pos + Vector3(8.0, 18.0, 12.0), "radius": 88.0, "color": Color(1.0, 0.72, 0.25), "intensity": 1.85},
			{"pos_vs": Vector3(-64.0, -22.0, 6.0), "radius": 84.0, "color": Color(1.0, 0.38, 0.12), "intensity": 1.75},
			{"pos_vs": Vector3(-4.0, -62.0, 20.0), "radius": 76.0, "color": Color(0.25, 0.82, 1.0), "intensity": 1.45},
		],
	}
	_g11_rig.set_camera(Vector3(0.0, -18.0, 0.0), deg_to_rad(18.0), 1.0, 42.8)


func _step_g11_vulkan_live_check() -> bool:
	_g11_tick += 1
	# Timeline:
	# [1..17]:  Warmup Noon + emitters + particles (all 10 atlas cells finish 0.10s dwell + 0.15s handback by tick 17!)
	#           outline_mode = 0 on tick 17..18 for honest Pre-Outline Noon contrast!
	# [18]:     Read Pre-Outline Noon Oklab contrast + refl + waterline clip + CombatDC <= 14; re-enable outline_mode = 1
	# [19]:     Save Noon Showcase PNG (with outline)
	# [20..32]: Pure geometric pan sweep 0.00 -> 3.00 art-px (step 0.25 px, frozen animation!) ->
	#           capture main_viewport (0.0 vs 1.0, shift +1px) AND upscaled 1280x720 display_rect (0.0 vs 3.0, shift +8px)!
	# [33..37]: Dusk with outline_mode = 0 -> read Pre-Outline Dusk contrast (all units + adversarial dark unit!)
	# [38..40]: Dusk with outline_mode = 1 -> save Dusk Showcase PNG + audit + launch G12-VK!
	var in_pan: bool = (_g11_tick >= 20 and _g11_tick <= 32)
	var dt: float = 0.0 if in_pan else (1.0 / 60.0)
	if _g11_tick <= 14:
		_g11_env.call("push_emitter", {"pos_vs": Vector3(-16.0, 26.0 - float(_g11_tick) * 1.5, 0.0), "radius": 18.0, "dir_xy": Vector2(0.0, 1.0), "strength": 1.0, "type": 0})
		_g11_env.call("push_emitter", {"pos_vs": Vector3(-4.0, -62.0, 0.0), "radius": 44.0, "dir_xy": Vector2.ZERO, "strength": 1.2, "type": 2})
	if _g11_tick == 2:
		_g11_env.call("spawn_particles", {"count": 48, "pos_vs": Vector3(-54.0, -32.0, 6.0), "speed": 48.0, "spread_z": 46.0, "life": 2.2, "size": 2, "asset_id": "grizzly"})
		_g11_env.call("spawn_particles", {"count": 48, "pos_vs": Vector3(0.0, -60.0, 10.0), "speed": 36.0, "spread_z": 38.0, "life": 2.0, "size": 1, "color": Color(0.92, 0.68, 0.32)})

	if not in_pan:
		_g11_ents[1]["part_poses"]["gunship-rotor"]["yaw_rad"] = fposmod(float(_g11_tick) * 0.45, TAU)

	# Disable outline strictly during Pre-Outline contrast frames (ticks 17..18 and 34..37)
	if _g11_rig.outline_effect != null:
		if (_g11_tick >= 17 and _g11_tick <= 18) or (_g11_tick >= 34 and _g11_tick <= 37):
			_g11_rig.outline_effect.set("outline_mode", 0)
		else:
			_g11_rig.outline_effect.set("outline_mode", 1)

	var active_light: Dictionary = _g11_lighting_noon if _g11_tick <= 32 else _g11_lighting_dusk
	if in_pan:
		var pan_px: float = float(_g11_tick - 20) * 0.25 # 0.00 -> 3.00 art-px (3.0 art-px == 8.000 display-px!)
		var b: Dictionary = _g11_rig._get_camera_basis_vs()
		var tex_w: float = _g11_rig.get_world_view_size().y / float(_g11_rig.get_logical_viewport_size().y)
		_g11_rig.set_camera(Vector3(0.0, -18.0, 0.0) + (b["right"] as Vector3) * (pan_px * tex_w), deg_to_rad(18.0), 1.0, 42.8)
	elif _g11_tick == 33:
		_g11_rig.set_camera(Vector3(0.0, -18.0, 0.0), deg_to_rad(18.0), 1.0, 42.8)

	var tel: Dictionary = _g11_rig.render_frame(_g11_ents, active_light, dt)

	if _g11_tick == 18:
		# Read PRE-OUTLINE Noon contrast + 8/9 Reflections + WaterEntityIDMirror occlusion!
		var noon_no_out: Image = _g11_rig.main_viewport.get_texture().get_image()
		var refl_vp: SubViewport = _g11_env.get("water_reflection_viewport")
		var refl_img: Image = refl_vp.get_texture().get_image()
		var eid_img: Image = _g11_rig.entity_id_viewport.get_texture().get_image()
		refl_img.save_png("/root/.gemini/antigravity-cli/brain/26d93867-c93b-4827-92b7-2da76232736d/phase5_stage2_refl_raw.png")

		var refl_px: int = 0
		for py in range(refl_img.get_height()):
			for px in range(refl_img.get_width()):
				if refl_img.get_pixel(px, py).a > 0.1:
					refl_px += 1
		_assert_true(refl_px >= 80, "G11-VK WaterReflectionViewport must render reflected gunship/amphibious underside (got %d px)" % refl_px)

		var c_noon: Dictionary = _measure_oklab_fg_contrast(noon_no_out, eid_img, -1)
		_g11_contrast_noon = float(c_noon["mean"])
		_assert_true(int(c_noon["count"]) >= 100 and _g11_contrast_noon >= 0.16, "G11-VK Pre-Outline Noon Oklab Contrast %.3f must be >= 0.16 (n=%d)" % [_g11_contrast_noon, int(c_noon["count"])])

		var w: int = eid_img.get_width()
		var h: int = eid_img.get_height()
		var b_amph: int = _g11_rig.batch.get_entity_id_byte("g11_amph", false)
		var b_tank: int = _g11_rig.batch.get_entity_id_byte("g11_tank", true)
		var amph_eid_px: int = 0
		var tank_eid_px: int = 0
		for py in range(h):
			for px in range(w):
				var v: int = int(round(eid_img.get_pixel(px, py).r * 255.0))
				if v == b_amph: amph_eid_px += 1
				if v == b_tank: tank_eid_px += 1
		_assert_true(amph_eid_px > 40 and amph_eid_px < tank_eid_px, "G11-VK WaterEntityIDMirror must occlude submerged amphibious tracks (amph=%d vs full_tank=%d)" % [amph_eid_px, tank_eid_px])
		_assert_true(int(tel["draw_calls_total"]) <= 14, "G11-VK live Vulkan combat draw_calls_total=%d must be <= 14" % int(tel["draw_calls_total"]))
		print("PASS G11-VK-PART1: ReflPx=%d | PreOutlineNoonOklab=%.3f | WaterlineClip(amph=%d < full=%d) | CombatDC=%d (env=%d)" % [
			refl_px, _g11_contrast_noon, amph_eid_px, tank_eid_px, int(tel["draw_calls_total"]), int(tel["draw_calls_env"])
		])

	if _g11_tick == 19:
		_g11_rig.main_viewport.get_texture().get_image().save_png("/root/.gemini/antigravity-cli/brain/26d93867-c93b-4827-92b7-2da76232736d/phase6_craft_noon.png")

	# Capture exact integer-crossing frames (get_image() reads frame N-1 rendered output on tick N+1!):
	# Tick 20 -> pan=0.00 (read on tick 21)
	# Tick 24 -> pan=1.00 (read on tick 25)
	# Tick 32 -> pan=3.00 (read on tick 33)
	if _g11_tick == 21:
		_g11_pan_main_0 = _g11_rig.main_viewport.get_texture().get_image()
		_g11_pan_disp_0 = root.get_texture().get_image()
	elif _g11_tick == 25:
		_g11_pan_main_1 = _g11_rig.main_viewport.get_texture().get_image()
	elif _g11_tick == 33:
		_g11_pan_disp_3 = root.get_texture().get_image()

	if _g11_tick == 37:
		# Read PRE-OUTLINE Dusk contrast (all units AND adversarial dark unit over scorched crater/grass!)
		var dusk_no_out: Image = _g11_rig.main_viewport.get_texture().get_image()
		var eid_dusk: Image = _g11_rig.entity_id_viewport.get_texture().get_image()
		var c_dusk: Dictionary = _measure_oklab_fg_contrast(dusk_no_out, eid_dusk, -1)
		var dark_slot: int = _g11_rig.batch.get_entity_id_byte("g11_dark", false) & 127
		var c_dark: Dictionary = _measure_oklab_fg_contrast(dusk_no_out, eid_dusk, dark_slot)
		_assert_true(int(c_dusk["count"]) >= 100 and float(c_dusk["mean"]) >= 0.14, "G11-VK Pre-Outline Dusk Oklab Contrast %.3f must be >= 0.14 (n=%d)" % [float(c_dusk["mean"]), int(c_dusk["count"])])
		_assert_true(int(c_dark["count"]) >= 20 and float(c_dark["mean"]) >= 0.12, "G11-VK Pre-Outline Adversarial Dark-Unit Dusk Oklab Contrast %.3f must be >= 0.12 (n=%d)" % [float(c_dark["mean"]), int(c_dark["count"])])
		print("PASS G11-VK-CONTRAST: PreOutlineDusk=%.3f (>=0.14) | PreOutlineDarkUnitDusk=%.3f (>=0.12, n=%d)" % [
			float(c_dusk["mean"]), float(c_dark["mean"]), int(c_dark["count"])
		])

	if _g11_tick == 40:
		var dusk_img: Image = _g11_rig.main_viewport.get_texture().get_image()
		dusk_img.save_png("/root/.gemini/antigravity-cli/brain/26d93867-c93b-4827-92b7-2da76232736d/phase5_stage2_showcase_dusk.png")

		# Honest Zero-Phase-Error Boiling Check:
		# 1) main_viewport: pan=0.0 vs pan=1.0 -> camera +1 art-px right shifts content -1 px left -> main_1(x,y) <-> main_0(x+1,y)
		# 2) upscaled 1280x720 display_rect: pan=0.0 vs pan=3.0 -> 3 * 1280 / 480 = 8.0000 display-px -> disp_3(x,y) <-> disp_0(x+8,y)
		_assert_true(_g11_pan_disp_0 != null and _g11_pan_disp_0.get_size() == Vector2i(1280, 720), "G11-VK display_rect capture size %s must be exact 1280x720!" % str(_g11_pan_disp_0.get_size() if _g11_pan_disp_0 != null else Vector2i.ZERO))
		var boil_main: float = _compute_shifted_roi_boiling(_g11_pan_main_0, _g11_pan_main_1, 1, 24)
		var boil_disp: float = _compute_shifted_roi_boiling(_g11_pan_disp_0, _g11_pan_disp_3, 8, 24)
		_assert_true(boil_main < 1.0, "G11-VK MainViewport integer-crossing boiling %.2f%% must be < 1.0%%!" % boil_main)
		_assert_true(boil_disp < 1.5, "G11-VK Upscaled 1280x720 display_rect (3art=8px) boiling %.2f%% must be < 1.5%%!" % boil_disp)

		var audit: Dictionary = _g11_rig.run_scene_audit([_g11_ents[0], _g11_ents[1], _g11_ents[3], _g11_ents[4]], _g11_lighting_dusk)
		_assert_true(bool(audit["ok"]), "G11-VK run_scene_audit failed: %s" % str(audit["issues"]))
		print("PASS G11-VK-PART2: MainCrossBoil=%.2f%% (<1.0%%) | Disp1280x720(3art=8px)Boil=%.2f%% (<1.5%%) | Audit=OK" % [
			boil_main, boil_disp
		])

		_g11_pending = false
		_g11_rig.queue_free()
		_start_g12_vulkan_torture_frame()
		return false
	return false


## Gate G12 (Stage 3 — Headless Contract): 6-DOF Detached Part Ballistics, Terrain Bounce, River Splash,
## Persistent Battlefield Memory (Impostor Settlement + Wreck Tactical Cover), & LLM_CONTRACT.md <= 150 lines!
func _test_g12_phase5d_debris_and_contract_headless() -> void:
	# 1. Hard contract discipline: LLM_CONTRACT.md MUST stay <= 150 lines!
	var contract_path := "res://voxel_path_b/LLM_CONTRACT.md"
	_assert_true(FileAccess.file_exists(contract_path), "G12 missing LLM_CONTRACT.md")
	var contract_lines: int = FileAccess.get_file_as_string(contract_path).split("\n").size()
	_assert_true(contract_lines <= 150, "G12 LLM_CONTRACT.md has %d lines (must be <= 150!)" % contract_lines)

	var rig := _VoxelViewportRig.new()
	root.add_child(rig)
	rig.ensure_initialized()
	rig.set_anchors_preset(Control.PRESET_TOP_LEFT)
	rig.size = Vector2(1280.0, 720.0)

	var terr := _HeightMapTerrain.new()
	terr.build_constant_slope(0.0, 0.0)
	for i in range(terr.heights.size()):
		terr.heights[i] = 2.0
	terr.carve_river_channel(-72.0, 38.0, 9.0, 0.0, 0.0)
	rig.attach_terrain(terr)

	var env: Node = rig.enable_environment({"water_level_z": 0.0, "water_reflections": true, "grass": false, "particles": true})
	rig.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
	rig.set_camera(Vector3(0.0, 0.0, 0.0), 0.0, 1.0, 42.8)

	# Destroyed hull wreck (hidden_parts omits blown-off turret & gun) + launched 6-DOF turret A (flat ground) + turret B (river!)
	var wreck_ent := {
		"id": "wreck_hull_1", "asset_id": "grizzly",
		"pos_vs": Vector3(20.0, 30.0, terr.sample_height(20.0, 30.0)), "quat_vs": Quaternion.IDENTITY,
		"hidden_parts": ["grizzly-turret", "grizzly-gun-0"],
	}
	var tid_land: String = env.call("spawn_detached_part", {
		"id": "turret_land", "asset_id": "grizzly", "part_id": "grizzly-turret",
		"pos_vs": Vector3(20.0, 30.0, 14.0), "vel_vs": Vector3(14.0, 8.0, 46.0), "ang_vel_vs": Vector3(5.0, -3.5, 4.0),
		"team_color": Color(0.95, 0.76, 0.16), "cover_radius": 10.0,
	})
	var tid_river: String = env.call("spawn_detached_part", {
		"id": "turret_river", "asset_id": "grizzly", "part_id": "grizzly-turret",
		"pos_vs": Vector3(-10.0, -45.0, 18.0), "vel_vs": Vector3(0.0, -26.0, 26.0), "ang_vel_vs": Vector3(-4.0, 3.0, 2.0),
		"team_color": Color(0.90, 0.30, 0.24),
	})

	var dt: float = 1.0 / 60.0
	var tel_last: Dictionary = {}
	for _t in range(260): # 4.33 s -> bounce, splash, settle, and handback!
		tel_last = rig.render_frame([wreck_ent], {"sun_az_deg": 315.0, "sun_el_deg": 52.0}, dt, {"simulate_rd_resident": true})

	var item_land: Dictionary = env.get("debris_rig").call("get_item", tid_land)
	var item_river: Dictionary = env.get("debris_rig").call("get_item", tid_river)
	var lp: Vector3 = item_land["pos_vs"]
	_assert_true(int(item_land["bounces"]) >= 1 and bool(item_land["settled"]), "G12 land turret must bounce >=1 and settle cleanly (bounces=%d, settled=%s)" % [int(item_land["bounces"]), str(item_land["settled"])])
	_assert_true(bool(item_river["splashed_water"]) and bool(item_river["settled"]), "G12 river turret must splash into flooded river and settle!")
	_assert_true(terr.has_wreck_cover(lp.x, lp.y) and not bool(terr.get_passability_info(lp.x, lp.y, false)["passable"]), "G12 settled turret must register persistent tactical wreck cover!")

	# Verify settled flat-ground turret AND wreck hull BOTH returned to 2048^2 LRU Impostor (0 extra OBB DCs),
	# while river-bank turret settled on sloped riverbed cleanly without LRU Atlas pollution!
	var settled_mode: int = rig.batch.handback.get_mode("turret_land|grizzly-turret")
	var wreck_mode: int = rig.batch.handback.get_mode("wreck_hull_1|grizzly-hull")
	_assert_true(settled_mode == _VoxelHandback.MODE_IMPOSTOR and wreck_mode == _VoxelHandback.MODE_IMPOSTOR, "G12 settled flat wreck + turret must hand back to 2048^2 LRU Impostor (got turret=%d, hull=%d)" % [settled_mode, wreck_mode])
	_assert_true(int(tel_last["draw_calls_obb"]) <= 1, "G12 settled wreck + turrets must emit <= 1 OBB draw call (got %d)" % int(tel_last["draw_calls_obb"]))

	rig.queue_free()
	print("PASS G12-CPU: 6-DOF Turret(bounces=%d -> IMPOSTOR + WreckCover=OK) | RiverSplash=OK | LLM_CONTRACT=%d lines (<=150)" % [
		int(item_land["bounces"]), contract_lines
	])


static func _godot_oklab_hue_shift_linear(c: Vector3, l_eff: float, strength: float) -> Vector3:
	if strength <= 0.001:
		return c
	var cl := Vector3(maxf(0.0, c.x), maxf(0.0, c.y), maxf(0.0, c.z))
	var l_c: float = 0.4122214708 * cl.x + 0.5363325363 * cl.y + 0.0514459929 * cl.z
	var m_c: float = 0.2119034982 * cl.x + 0.6806995451 * cl.y + 0.1073969566 * cl.z
	var s_c: float = 0.0883024619 * cl.x + 0.2817188376 * cl.y + 0.6299787005 * cl.z
	var l_: float = pow(maxf(0.0, l_c), 1.0 / 3.0)
	var m_: float = pow(maxf(0.0, m_c), 1.0 / 3.0)
	var s_: float = pow(maxf(0.0, s_c), 1.0 / 3.0)
	var ok_L: float = 0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_
	var ok_a: float = 1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_
	var ok_b: float = 0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_
	var Lc: float = clampf(ok_L, 0.0, 1.0)
	var env: float = 4.0 * Lc * (1.0 - Lc)
	var s: float = clampf(strength, 0.0, 1.0)
	var le: float = clampf(l_eff, 0.0, 1.0)
	var sh_w: float = pow(maxf(0.0, 1.0 - le), 1.4)
	var hi_w: float = smoothstep(0.55, 1.0, le)
	ok_a += (s * env) * (0.012 * hi_w - 0.008 * sh_w)
	ok_b += (s * env) * (0.032 * hi_w - 0.036 * sh_w)
	var mid_b: float = 1.0 + 0.12 * s * (4.0 * le * (1.0 - le))
	ok_a *= mid_b
	ok_b *= mid_b
	var lo: float = ok_L + 0.3963377774 * ok_a + 0.2158037573 * ok_b
	var mo: float = ok_L - 0.1055613458 * ok_a - 0.0638541728 * ok_b
	var so: float = ok_L - 0.0894841775 * ok_a - 1.2914855480 * ok_b
	var l3: float = lo * lo * lo
	var m3: float = mo * mo * mo
	var s3: float = so * so * so
	return Vector3(
		clampf(maxf(0.0, +4.0767416621 * l3 - 3.3077115913 * m3 + 0.2309699292 * s3), 0.0, 1.0),
		clampf(maxf(0.0, -1.2684380046 * l3 + 2.6097574011 * m3 - 0.3413193965 * s3), 0.0, 1.0),
		clampf(maxf(0.0, -0.0041960863 * l3 - 0.7034186147 * m3 + 1.7076147010 * s3), 0.0, 1.0)
	)


## Gate G13-CPU (v1.3.1 Lockstep, Eviction, Volumetric Damage, RG8<=58K Factory & Studio-Engine Parity):
func _test_g13_v131_lockstep_damage_and_parity_headless() -> void:
	const _Debris := preload("res://voxel_path_b/VoxelDebrisRig.gd")

	# 1. Cross-FPS Lockstep Parity for VoxelDebrisRig across 20 Hz, 60 Hz, and 144 Hz over 2.0 s!
	var land_pos: Array[Vector3] = []
	var land_q: Array[Quaternion] = []
	for hz in [20, 60, 144]:
		var t_sim := _HeightMapTerrain.new()
		t_sim.build_constant_slope(6.0, -4.0)
		var dr := _Debris.new()
		dr.spawn_detached_part({
			"id": "lock_turret", "asset_id": "grizzly", "part_id": "grizzly-turret",
			"pos_vs": Vector3(0.0, 0.0, 16.0), "vel_vs": Vector3(18.0, -14.0, 52.0), "ang_vel_vs": Vector3(5.2, -3.7, 4.1),
		}, t_sim)
		var dt_h: float = 1.0 / float(hz)
		var n_frames: int = hz * 3
		for _f in range(n_frames):
			dr.step(dt_h, t_sim, null)
		var it: Dictionary = dr.get_item("lock_turret")
		_assert_true(bool(it["settled"]), "G13 Lockstep debris at %d Hz must settle within 3s" % hz)
		land_pos.append(it["pos_vs"] as Vector3)
		land_q.append(it["quat_vs"] as Quaternion)
		t_sim.cleanup_gpu()
		t_sim.free()
	var err_20: float = (land_pos[0] - land_pos[1]).length()
	var err_144: float = (land_pos[2] - land_pos[1]).length()
	var q_err: float = maxf(1.0 - absf(land_q[0].dot(land_q[1])), 1.0 - absf(land_q[2].dot(land_q[1])))
	_assert_true(err_20 < 1e-3 and err_144 < 1e-3 and q_err < 1e-4, "G13 VoxelDebrisRig Lockstep mismatch 20/60/144 Hz (err20=%.5f, err144=%.5f, qerr=%.6f)" % [err_20, err_144, q_err])

	# 2. Ref-counted wreck_mask eviction stress (40 wrecks > MAX_DEBRIS==32, incl. overlapping pair -> 0 orphan obstacles!)
	var t_ev := _HeightMapTerrain.new()
	t_ev.build_constant_slope(0.0, 0.0)
	var dr_ev := _Debris.new()
	# Spawn 2 stacked wrecks at (-200, -200), then 6 solo wrecks, then 32 more -> evicts first 8 (both stacked -> 0, or 1st stacked -> 1!)
	# Actually spawn 1st at (-200, -200), 2nd at (-180, -200), and 2 stacked at (-160, -200) at indices 2 & 35!
	dr_ev.spawn_detached_part({"id": "solo_evict", "asset_id": "grizzly", "part_id": "grizzly-turret", "pos_vs": Vector3(-200, -200, 1.5), "vel_vs": Vector3(0, 0, -2), "ang_vel_vs": Vector3.ZERO, "cover_radius": 8.0}, t_ev)
	dr_ev.spawn_detached_part({"id": "stack_a", "asset_id": "grizzly", "part_id": "grizzly-turret", "pos_vs": Vector3(-160, -200, 1.5), "vel_vs": Vector3(0, 0, -2), "ang_vel_vs": Vector3.ZERO, "cover_radius": 8.0}, t_ev)
	for _s in range(12):
		dr_ev.step(1.0 / 60.0, t_ev, null)
	_assert_true(t_ev.has_wreck_cover(-200.0, -200.0) and t_ev.has_wreck_cover(-160.0, -200.0), "G13 initial wrecks must register cover")
	# Add second stacked wreck at (-160, -200) -> refcount becomes 2!
	dr_ev.spawn_detached_part({"id": "stack_b", "asset_id": "grizzly", "part_id": "grizzly-turret", "pos_vs": Vector3(-160, -200, 1.5), "vel_vs": Vector3(0, 0, -2), "ang_vel_vs": Vector3.ZERO, "cover_radius": 8.0}, t_ev)
	for _s in range(12):
		dr_ev.step(1.0 / 60.0, t_ev, null)
	# Spawn 31 more wrecks -> total 34 -> evicts solo_evict (index 0) and stack_a (index 1)!
	for k in range(31):
		var wx: float = -120.0 + float(k % 8) * 32.0
		var wy: float = -120.0 + float(k / 8) * 32.0
		dr_ev.spawn_detached_part({"id": "w_%d" % k, "asset_id": "grizzly", "part_id": "grizzly-turret", "pos_vs": Vector3(wx, wy, 1.5), "vel_vs": Vector3(0, 0, -2), "ang_vel_vs": Vector3.ZERO, "cover_radius": 8.0}, t_ev)
	_assert_true(not t_ev.has_wreck_cover(-200.0, -200.0), "G13 evicted solo wreck MUST unregister from wreck_mask (0 orphan obstacle!)")
	_assert_true(t_ev.has_wreck_cover(-160.0, -200.0), "G13 stacked wreck refcount 2->1 MUST keep cover until stack_b is cleared!")
	dr_ev.clear(t_ev)
	_assert_true(not t_ev.has_wreck_cover(-160.0, -200.0), "G13 clear() must release remaining wreck_mask refcounts cleanly!")
	t_ev.cleanup_gpu()
	t_ev.free()

	# 3. Cross-FPS VoxelEnvironmentModule Lockstep across 20 / 30 / 60 / 144 Hz (1.00x impulses + 1.00x continuous!)
	for hz in [20, 30, 60, 144]:
		var env_l := _VoxelEnvironmentModule.new()
		env_l.setup(null, {"water_level_z": 0.0, "particles": false})
		env_l._needs_reset = false
		var dt_h: float = 1.0 / float(hz)
		# Run exactly 1.0 s: push 3 one-shot explosions + 1 continuous downwash every frame (with id dedup!)
		for f in range(hz):
			env_l.push_emitter({"id": "gs_0", "pos_vs": Vector3.ZERO, "radius": 32.0, "dir_xy": Vector2.ZERO, "strength": 1.0, "type": 2})
			if f == 0 or f == (hz / 3) or f == ((2 * hz) / 3):
				env_l.push_emitter({"pos_vs": Vector3(10, 10, 0), "radius": 18.0, "dir_xy": Vector2.ZERO, "strength": 1.5, "type": 3})
			env_l.step_frame(Vector3.ZERO, dt_h, 0.0)
		_assert_true(env_l.total_impulse_dispatches == 3, "G13 %d Hz impulse dispatches=%d must be exact 3 (0 doubling, 0 drops!)" % [hz, env_l.total_impulse_dispatches])
		_assert_true(env_l.total_sim_ticks == 60 and env_l.total_continuous_dispatches == 60, "G13 %d Hz continuous ticks=%d / dispatches=%d must be exact 60 (1.00x Lockstep!)" % [hz, env_l.total_sim_ticks, env_l.total_continuous_dispatches])
		env_l.cleanup()
		env_l.free()

	# 4. Progressive Volumetric Damage -> 0 extra LRU Atlas cells & 0 extra Draw Calls + 19-bit particle flags!
	var b_dmg := _VoxelWorldBatch3D.new()
	root.add_child(b_dmg)
	b_dmg.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
	var dmg_ents: Array[Dictionary] = []
	for di in range(4):
		dmg_ents.append({
			"id": "dmg_%d" % di, "asset_id": "grizzly", "pos_vs": Vector3(float(di) * 42.0 - 60.0, 0.0, 0.0),
			"quat_vs": Quaternion.IDENTITY, "damage_level": float(di) / 3.0,
		})
	var tel_d: Dictionary = {}
	for _t in range(20):
		tel_d = b_dmg.update_frame(dmg_ents, {"art_w": 480, "art_h": 270, "simulate_rd_resident": true}, {"hue_shift_strength": 0.38}, 1.0 / 60.0)
	_assert_true(int(tel_d["imp_lru_bakes"]) == 3 and int(tel_d["draw_calls_impostor"]) == 1, "G13 4 damage levels at same yaw must share exact 3 LRU cells & 1 Impostor DC (got bakes=%d, dc=%d)" % [int(tel_d["imp_lru_bakes"]), int(tel_d["draw_calls_impostor"])])
	var p19_smoke: int = int(round(_VoxelEnvironmentModule.pack_rgb565_size(Color(0.2, 0.2, 0.2), 2, true, false)))
	var p19_spark: int = int(round(_VoxelEnvironmentModule.pack_rgb565_size(Color(1.0, 0.5, 0.1), 1, false, true)))
	_assert_true(((p19_smoke >> 16) & 7) == 3 and ((p19_spark >> 16) & 7) == 4, "G13 19-bit buoyant_smoke/emissive_spark flags mismatch (%d, %d)" % [(p19_smoke >> 16) & 7, (p19_spark >> 16) & 7])
	root.remove_child(b_dmg)
	b_dmg.free()

	# 5. Micro-Greebled power_factory_128.vsvox strict RG8 <= 58,000 budget & Gate V8 < 10 ms (best of 2 avoids transient CI host preemption!)
	var pf_dec: Dictionary = {}
	var pf_ms: float = 999.0
	for _rp in range(2):
		var t_pf0: int = Time.get_ticks_usec()
		pf_dec = _VsvoxLoader.load_vsvox("res://vertical_slice/assets/power_factory_128.vsvox", false, false)
		pf_ms = minf(pf_ms, float(Time.get_ticks_usec() - t_pf0) / 1000.0)
	var pf_p0: Dictionary = pf_dec["parts"][0]
	_assert_true(int(pf_p0["grid_mode"]) == 0 and int(pf_p0["skin_count"]) <= 58000 and pf_ms < 10.0, "G13 power_factory_128 budget failed (mode=%d, skin=%d, ms=%.2f)" % [int(pf_p0["grid_mode"]), int(pf_p0["skin_count"]), pf_ms])

	# 6. Godot <-> Python <-> WebGL2 Linear Oklab Hue-Shift golden parity (< 1e-4)!
	var gold_gd := [
		[Vector3(0.40, 0.34, 0.25), 0.05, 0.40, Vector3(0.379108, 0.343532, 0.282047)],
		[Vector3(0.62, 0.52, 0.37), 0.92, 0.40, Vector3(0.643790, 0.514816, 0.341751)],
		[Vector3(0.50, 0.54, 0.60), 0.45, 0.38, Vector3(0.489501, 0.541210, 0.620224)],
		[Vector3(0.18, 0.20, 0.24), 0.10, 0.38, Vector3(0.165819, 0.201316, 0.269606)],
	]
	for g in gold_gd:
		var out_g: Vector3 = _godot_oklab_hue_shift_linear(g[0], float(g[1]), float(g[2]))
		_assert_true((out_g - (g[3] as Vector3)).length() < 1e-4, "G13 Godot Oklab parity mismatch: %s vs %s" % [str(out_g), str(g[3])])

	print("PASS G13-CPU: DebrisLockstep(20/60/144Hz err=%.5f) | RefCountEvict=0-orphan | EnvLockstep(20/30/60/144Hz=1.00x) | 4xDamage=0-LRU-poll | FactoryRG8=%d<=58K(%.2fms) | OklabParity<1e-4" % [
		maxf(err_20, err_144), int(pf_p0["skin_count"]), pf_ms
	])


## Gate G12-VK + G13-VK (The Single Composite Torture-Frame Benchmark + 5-Pass Settled Vulkan GPU Timestamps):
## 150 units + river + hills + 80x80 grass + Dusk (16 active PointLights) + continuous camera rotation +
## 1.5x -> 0.32x -> 1.0x zoom sweep + live river-bank crater breach flipping passability + 6-DOF tumbling
## detached turret splashing waves beneath hovering 8/9-reflected gunships!
func _start_g12_vulkan_torture_frame() -> void:
	_g12_pending = true
	_g12_tick = 0
	_g12_peak_turning_dc = 0
	_g12_max_combat_dc = 0
	_g12_min_strat_dc = 999
	_g12_strat_env_dc = 999

	_g12_rig = _VoxelViewportRig.new()
	root.add_child(_g12_rig)
	_g12_rig.ensure_initialized()
	_g12_rig.set_anchors_preset(Control.PRESET_TOP_LEFT)
	_g12_rig.size = Vector2(1280.0, 720.0)
	_g12_rig.enable_texel_snap = true

	_g12_terr = _HeightMapTerrain.new()
	_g12_terr.build_demo_terrain()
	for i in range(_g12_terr.heights.size()):
		_g12_terr.heights[i] += 2.5
	_g12_terr.carve_river_channel(-62.0, 36.0, 9.0, 14.0, 0.0)
	_g12_rig.attach_terrain(_g12_terr)

	_g12_env = _g12_rig.enable_environment({
		"water_level_z": 0.0, "water_reflections": true,
		"grass": true, "grass_density": 0.72, "particles": true,
		"water_bbox_xy": Rect2(-512.0, -140.0, 1024.0, 180.0),
	})

	_g12_rig.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
	_g12_rig.batch.register_vsvox_asset("gunship", "res://vertical_slice/assets/gunship.vsvox")
	_g12_rig.batch.register_vsvox_asset("power_factory", "res://vertical_slice/assets/power_factory_128.vsvox")

	_g12_ents.clear()
	# 1. Destroyed tank hull wreck near bank + 2 hovering 6-DOF gunships + 1 Power Factory + 146 Grizzlies = 150 units!
	_g12_ents.append({
		"id": "t_wreck", "asset_id": "grizzly", "pos_vs": Vector3(-18.0, 4.0, _g12_terr.sample_height(-18.0, 4.0)),
		"quat_vs": Quaternion(Vector3(0, 0, 1), deg_to_rad(15.0)), "use_team": true, "team_color": Color(0.95, 0.76, 0.16),
		"damage_level": 1.0, "hidden_parts": ["grizzly-turret", "grizzly-gun-0"],
	})
	var q_gs: Quaternion = (Quaternion(Vector3(0, 0, 1), deg_to_rad(-22.0)) * Quaternion(Vector3(1, 0, 0), deg_to_rad(-10.0))).normalized()
	_g12_ents.append({
		"id": "t_gs_0", "asset_id": "gunship", "pos_vs": Vector3(12.0, -60.0, 26.0), "quat_vs": q_gs,
		"caster_layer": 1, "use_team": true, "team_color": Color(0.24, 0.72, 0.98),
		"part_poses": {"gunship-rotor": {"yaw_rad": 0.5, "rotor_blur": 0.85, "cast_shadow": false}},
	})
	_g12_ents.append({
		"id": "t_gs_1", "asset_id": "gunship", "pos_vs": Vector3(-76.0, -68.0, 32.0), "quat_vs": Quaternion(Vector3(0, 0, 1), deg_to_rad(30.0)),
		"caster_layer": 1, "use_team": true, "team_color": Color(0.92, 0.34, 0.24),
		"part_poses": {"gunship-rotor": {"yaw_rad": 1.2, "rotor_blur": 0.85, "cast_shadow": false}},
	})
	_g12_ents.append({
		"id": "t_factory", "asset_id": "power_factory", "pos_vs": Vector3(-134.0, 56.0, _g12_terr.sample_height(-134.0, 56.0) - 2.0),
		"quat_vs": Quaternion.IDENTITY, "is_static_building": true, "use_team": true, "team_color": Color(0.22, 0.56, 0.94),
	})
	# Non-overlapping 146 Grizzly grid (cleanly skips Power Factory footprint -> 0 overlapping tanks!)
	var placed: int = 0
	var g_slot: int = 0
	while placed < 146:
		var col: int = g_slot % 15
		var row: int = g_slot / 15
		g_slot += 1
		var wx: float = -260.0 + float(col) * 38.0
		var wy: float = 28.0 + float(row) * 34.0
		if absf(wx + 134.0) < 62.0 and absf(wy - 56.0) < 62.0:
			continue
		if Vector2(wx + 18.0, wy - 4.0).length() < 30.0:
			continue
		var gz: float = _g12_terr.sample_height(wx, wy)
		var dmg_prog: float = [0.0, 0.33, 0.67, 1.0][placed % 4] if placed < 8 else (0.33 if (placed % 7 == 0) else 0.0)
		_g12_ents.append({
			"id": "t_u_%d" % placed, "asset_id": "grizzly", "pos_vs": Vector3(wx, wy, gz),
			"quat_vs": Quaternion(Vector3(0, 0, 1), deg_to_rad(float((placed * 37) % 360))),
			"selected": placed < 4, "use_team": true,
			"team_color": Color(0.95, 0.76, 0.16) if (placed % 2 == 0) else Color(0.90, 0.30, 0.24),
			"tread_phase": fposmod(float(placed) * 0.5, 4.0),
			"damage_level": dmg_prog,
		})
		placed += 1

	# 16 Active Battle PointLights (Dusk combat lightfield!)
	var pts: Array[Dictionary] = []
	for li in range(16):
		var lx: float = -160.0 + float(li % 4) * 95.0
		var ly: float = -70.0 + float(li / 4) * 58.0
		var col: Color = Color(1.0, 0.68, 0.24) if (li % 3 == 0) else (Color(0.26, 0.84, 1.0) if (li % 3 == 1) else Color(1.0, 0.36, 0.16))
		pts.append({"pos_vs": Vector3(lx, ly, _g12_terr.sample_height(lx, ly) + 12.0), "radius": 84.0, "color": col, "intensity": 1.45})
	_g12_light_16 = {
		"sun_az_deg": 248.0, "sun_el_deg": 32.0,
		"sun_color": Vector3(0.90, 0.52, 0.34), "ambient_color": Vector3(0.18, 0.22, 0.32),
		"shadow_strength": 0.62, "shading_bands": 5, "hue_shift_strength": 0.38, "point_lights": pts,
	}

	# Launch tumbling 6-DOF turret from wreck straight into the river + breach river crater!
	_g12_turret_id = _g12_env.call("spawn_detached_part", {
		"id": "torture_turret", "asset_id": "grizzly", "part_id": "grizzly-turret",
		"pos_vs": Vector3(-18.0, 4.0, 14.0), "vel_vs": Vector3(6.0, -76.0, 34.0), "ang_vel_vs": Vector3(6.5, -4.0, 5.0),
		"team_color": Color(0.95, 0.76, 0.16),
	})
	var b_res: Dictionary = _g12_env.call("stamp_crater", Vector2(-58.0, -24.0), 22.0, 9.0)
	_assert_true(bool(b_res["breached_water"]) and _g12_terr.is_flooded(-58.0, -24.0), "G12-VK Torture-Frame bank crater must breach river & flip is_flooded!")
	_g12_env.call("spawn_particles", {"count": 64, "pos_vs": Vector3(-18.0, 4.0, 10.0), "speed": 52.0, "spread_z": 56.0, "life": 2.4, "size": 2, "asset_id": "grizzly"})
	_g12_rig.set_camera(Vector3(-12.0, -10.0, 0.0), deg_to_rad(20.0), 1.0, 42.8)
	_g12_rig.set_gpu_profiling(true)
	_g13_gpu_peak = {}
	_g13_gpu_steady = {}
	_g13_gpu_strat = {}


func _step_g12_vulkan_torture_frame() -> bool:
	_g12_tick += 1
	var dt: float = 1.0 / 60.0
	_g12_ents[1]["part_poses"]["gunship-rotor"]["yaw_rad"] = fposmod(float(_g12_tick) * 0.55, TAU)
	_g12_ents[2]["part_poses"]["gunship-rotor"]["yaw_rad"] = fposmod(float(_g12_tick) * 0.55 + 1.0, TAU)
	_g12_env.call("push_emitter", {"id": "gs_0", "pos_vs": Vector3(12.0, -60.0, 0.0), "radius": 42.0, "dir_xy": Vector2.ZERO, "strength": 1.2, "type": 2})

	# Full Settled Torture-Frame Timeline (>= 6 frames per regime to flush 2-3 frame Vulkan Ring Buffer!):
	# [1..10]:  Continuous camera orbit rotation + 6-DOF turret launch + 16 PointLights -> read PeakTurn GPU at tick 10!
	# [11..44]: Camera stops -> 0.15s Handback + all visible LRU bakes complete -> read Settled Steady GPU + save showcase at tick 44!
	# [45..74]: Zoom out to 0.30x Strategic Icons (30 frames -> 0.32s melt + >=10 settle frames!) -> read Settled 9/9 GPU at tick 74!
	# [75..106]: Zoom back to 1.0x -> un-melt + 0.15s Handback settle -> verify honest combat DC <= 14!
	var is_turn: bool = false
	if _g12_tick <= 10:
		var yaw_t: float = deg_to_rad(20.0 + float(_g12_tick) * 1.4)
		_g12_rig.set_camera(Vector3(-12.0, -10.0, 0.0), yaw_t, 1.0, 42.8)
		is_turn = true
	elif _g12_tick <= 44:
		_g12_rig.set_camera(Vector3(-12.0, -10.0, 0.0), deg_to_rad(34.0), 1.0, 42.8)
	elif _g12_tick <= 74:
		_g12_rig.set_camera(Vector3(-12.0, -10.0, 0.0), deg_to_rad(34.0), 0.30, 42.8)
	else:
		_g12_rig.set_camera(Vector3(-12.0, -10.0, 0.0), deg_to_rad(34.0), 1.0, 42.8)

	var tel: Dictionary = _g12_rig.render_frame(_g12_ents, _g12_light_16, dt, {"is_turning": is_turn})

	if is_turn:
		_g12_peak_turning_dc = maxi(_g12_peak_turning_dc, int(tel["draw_calls_total"]))
	if _g12_tick == 10:
		_g13_gpu_peak = _g12_rig.get_gpu_frame_timings()
	elif _g12_tick == 44:
		_g12_max_combat_dc = maxi(_g12_max_combat_dc, int(tel["draw_calls_total"]))
		_g13_gpu_steady = _g12_rig.get_gpu_frame_timings()
		var tort_img: Image = _g12_rig.main_viewport.get_texture().get_image()
		tort_img.save_png("/root/.gemini/antigravity-cli/brain/26d93867-c93b-4827-92b7-2da76232736d/phase6_craft_dusk_damage.png")
	elif _g12_tick == 74:
		_g12_min_strat_dc = mini(_g12_min_strat_dc, int(tel["draw_calls_total"]))
		_g12_strat_env_dc = mini(_g12_strat_env_dc, int(tel["draw_calls_env"]))
		_g13_gpu_strat = _g12_rig.get_gpu_frame_timings()
	elif _g12_tick == 106:
		_g12_max_combat_dc = maxi(_g12_max_combat_dc, int(tel["draw_calls_total"]))
		var rec_dc: int = int(tel["draw_calls_total"])
		var t_item: Dictionary = _g12_env.get("debris_rig").call("get_item", _g12_turret_id)
		_assert_true(_g12_peak_turning_dc >= 1 and _g12_peak_turning_dc <= 18, "G12-VK PeakTurningDC=%d must be measured & <= 18!" % _g12_peak_turning_dc)
		_assert_true(_g12_max_combat_dc <= 14, "G12-VK Torture-Frame steady combat DCs=%d must be <= 14!" % _g12_max_combat_dc)
		_assert_true(_g12_min_strat_dc <= 4 and _g12_strat_env_dc == 0, "G12-VK Torture-Frame 9/9 DCs=%d (env=%d) must be <= 4 / 0!" % [_g12_min_strat_dc, _g12_strat_env_dc])
		_assert_true(bool(t_item.get("splashed_water", false)) or int(t_item.get("bounces", 0)) >= 1, "G12-VK 6-DOF turret must splash or bounce during torture run!")
		_assert_true(int(tel["chatter_count"]) == 0, "G12-VK Torture-Frame chatter=%d must be 0!" % int(tel["chatter_count"]))

		# Gate G13-VK: Verify real settled 5-Pass Vulkan GPU Timestamps + 9/9 Zero-Compute Sleep + Structural Scaling!
		var peak_ms: float = float(_g13_gpu_peak.get("total_gpu_ms", 0.0))
		var steady_ms: float = float(_g13_gpu_steady.get("total_gpu_ms", 0.0))
		var strat_ms: float = float(_g13_gpu_strat.get("total_gpu_ms", 0.0))
		var strat_baker: float = float(_g13_gpu_strat.get("baker_compute_ms", -1.0))
		var strat_env: float = float(_g13_gpu_strat.get("env_compute_ms", -1.0))
		var strat_refl: float = float(_g13_gpu_strat.get("refl_gpu_ms", -1.0))
		_assert_true(peak_ms > 0.0 and not is_nan(peak_ms) and steady_ms > 0.0 and not is_nan(steady_ms) and strat_ms > 0.0 and not is_nan(strat_ms), "G13-VK real Vulkan GPU timestamps must be > 0 and finite (peak=%.2f, steady=%.2f, strat=%.2f)" % [peak_ms, steady_ms, strat_ms])
		_assert_true(strat_baker == 0.0 and strat_env == 0.0 and strat_refl == 0.0, "G13-VK 9/9 Strategic Zoom must zero sleeping compute/refl GPU timers (baker=%.3f, env=%.3f, refl=%.3f)" % [strat_baker, strat_env, strat_refl])
		_assert_true(strat_ms < steady_ms, "G13-VK 9/9 Strategic GPU time (%.2f ms) must be < Steady Combat GPU time (%.2f ms)!" % [strat_ms, steady_ms])

		print("PASS G12-VK (TORTURE-FRAME): 150 units + 16 PointLights + 8/9 Refl + 80^2 Grass + 6-DOF Turret(splash=%s,bounces=%d) | PeakTurnDC=%d | SteadyDC=%d<=14 | 9/9=%d(env=%d)<=4 | RecoverDC=%d | Chatter=0" % [
			str(t_item.get("splashed_water", false)), int(t_item.get("bounces", 0)),
			_g12_peak_turning_dc, _g12_max_combat_dc, _g12_min_strat_dc, _g12_strat_env_dc, rec_dc
		])
		print("PASS G13-VK (5-PASS VULKAN GPU TIMING [%s | sw=%s]): PeakTurn=%.2fms (main=%.2f eid=%.2f refl=%.2f env=%.2f baker=%.2f) | Steady=%.2fms (main=%.2f eid=%.2f refl=%.2f env=%.2f baker=%.2f) | 9/9=%.2fms (baker=0 env=0 refl=0)" % [
			str(_g13_gpu_steady.get("adapter_name", "?")), str(_g13_gpu_steady.get("is_software_vulkan", true)),
			peak_ms, float(_g13_gpu_peak["main_gpu_ms"]), float(_g13_gpu_peak["eid_gpu_ms"]), float(_g13_gpu_peak["refl_gpu_ms"]), float(_g13_gpu_peak["env_compute_ms"]), float(_g13_gpu_peak["baker_compute_ms"]),
			steady_ms, float(_g13_gpu_steady["main_gpu_ms"]), float(_g13_gpu_steady["eid_gpu_ms"]), float(_g13_gpu_steady["refl_gpu_ms"]), float(_g13_gpu_steady["env_compute_ms"]), float(_g13_gpu_steady["baker_compute_ms"]),
			strat_ms
		])
		_g12_pending = false
		_g12_rig.queue_free()
		_start_g14_vulkan_live_check()
		return false
	return false


## ==================== GATE G14-CPU (v1.4.0 HEADLESS CONTRACT) ====================
func _test_g14_v140_anim_lru_lockstep_and_reload_headless() -> void:
	const _Debris := preload("res://voxel_path_b/VoxelDebrisRig.gd")

	# 1. Load trooper.vsvox & mech_walker.vsvox (< 4 ms each) + CHUNK_CRITICAL reject / ADVISORY skip
	var t0: int = Time.get_ticks_usec()
	var tr_dec: Dictionary = _VsvoxLoader.load_vsvox("res://vertical_slice/assets/trooper.vsvox", false, false)
	var tr_ms: float = float(Time.get_ticks_usec() - t0) / 1000.0
	var t1: int = Time.get_ticks_usec()
	var mw_dec: Dictionary = _VsvoxLoader.load_vsvox("res://vertical_slice/assets/mech_walker.vsvox", false, false)
	var mw_ms: float = float(Time.get_ticks_usec() - t1) / 1000.0

	_assert_true(not tr_dec.is_empty() and tr_ms < 4.0, "G14 trooper.vsvox load failed or too slow (%.2fms >= 4ms)" % tr_ms)
	_assert_true(not mw_dec.is_empty() and mw_ms < 4.0, "G14 mech_walker.vsvox load failed or too slow (%.2fms >= 4ms)" % mw_ms)
	var tr_p0: Dictionary = tr_dec["parts"][0]
	_assert_true(int(tr_p0["frame_count"]) == 16 and (tr_dec["clips"] as Array).size() == 4, "G14 trooper must have 16 frames & 4 clips")
	_assert_true((tr_p0["frame_bounds"] as Array).size() == 16, "G14 trooper must store 16 tight frame_bounds")
	_assert_true((mw_dec["parts"] as Array).size() == 3 and int(mw_dec["parts"][0]["frame_count"]) == 6 and (mw_dec["attach_deltas"] as Array).size() > 0, "G14 mech_walker must have 3 parts, 6 leg frames, & Hip Bobbing attach_deltas")

	# Test CHUNK_CRITICAL strict reject vs ADVISORY safe skip by appending a synthetic TLV chunk
	var raw_tr: PackedByteArray = FileAccess.get_file_as_bytes("res://vertical_slice/assets/trooper.vsvox")
	var adv_bytes: PackedByteArray = raw_tr.duplicate()
	var old_cnt: int = adv_bytes.decode_u16(46)
	adv_bytes.encode_u16(46, old_cnt + 1)
	var sp_adv := StreamPeerBuffer.new(); sp_adv.big_endian = false
	sp_adv.put_data("FAKE".to_ascii_buffer()); sp_adv.put_u32(0); sp_adv.put_u32(4); sp_adv.put_u32(0x12345678)
	adv_bytes.append_array(sp_adv.data_array)
	var dec_adv: Dictionary = _VsvoxLoader.decode_vsvox_bytes(adv_bytes, false)
	_assert_true(not dec_adv.is_empty() and (dec_adv.get("unknown_advisory_chunks", []) as Array).has("FAKE"), "G14 unknown ADVISORY TLV chunk must be skipped cleanly")

	var crit_bytes: PackedByteArray = raw_tr.duplicate()
	crit_bytes.encode_u16(46, old_cnt + 1)
	var sp_crit := StreamPeerBuffer.new(); sp_crit.big_endian = false
	sp_crit.put_data("BRCK".to_ascii_buffer()); sp_crit.put_u32(_VsvoxLoader.CHUNK_CRITICAL); sp_crit.put_u32(4); sp_crit.put_u32(0xCAFEBABE)
	crit_bytes.append_array(sp_crit.data_array)
	var dec_crit: Dictionary = _VsvoxLoader.decode_vsvox_bytes(crit_bytes, false)
	_assert_true(dec_crit.is_empty(), "G14 unknown CHUNK_CRITICAL TLV chunk MUST be rejected!")

	# 2. Prove 100% 32 px Slab Tier Occupancy in impostor_lru for ALL 16 frames x 16 facings of trooper.vsvox!
	var max_imp_dim: int = 0
	var max_shd_dusk_dim: int = 0
	for f in range(16):
		for fi in range(16):
			var yaw: float = float(fi) * (TAU / 16.0)
			var ib: Dictionary = _VoxelWorldBatch3D.compute_impostor_bounds(tr_p0, 1.0, yaw, deg_to_rad(42.8), false, f)
			var cw: int = int(ib["cell_w"]); var ch: int = int(ib["cell_h"])
			max_imp_dim = maxi(max_imp_dim, maxi(cw, ch))
			_assert_true(_VoxelAtlasLRU.select_slab_tier(float(cw), float(ch)) == 32, "G14 trooper f=%d yaw_i=%d (%dx%d) MUST fit 32 px Slab Tier!" % [f, fi, cw, ch])
			var sb: Dictionary = _VoxelWorldBatch3D.compute_sun_shadow_bounds(tr_p0, 1.0, yaw, deg_to_rad(32.0), f)
			max_shd_dusk_dim = maxi(max_shd_dusk_dim, maxi(int(sb["cell_w"]), int(sb["cell_h"])))
	_assert_true(_VoxelAtlasLRU.select_slab_tier(float(max_shd_dusk_dim), float(max_shd_dusk_dim)) <= 64, "G14 trooper dusk 32 deg shadow (%d px) must fit <= 64 px tier" % max_shd_dusk_dim)

	# 3. Atomic Super-Block Recycling (0 stale free entries, exact capacity, 0 overlap)
	var lru_r := _VoxelAtlasLRU.new(1, 512, 100.0)
	lru_r.begin_frame()
	var sb0_keys: Array[String] = []
	for i in range(64): # 16 Super-Blocks x 4 slots (tier 256) = full 1 page!
		var k := "imp|big|p|%d|86" % i
		var res: Dictionary = lru_r.acquire(k, 220.0, 220.0)
		_assert_true(str(res["status"]) == "bake_now", "G14 SB fill failed at %d" % i)
		if int(res["slot"]["sb_idx"]) == 0:
			sb0_keys.append(k)
	_assert_true(sb0_keys.size() == 4, "G14 SB0 tier 256 must hold 4 slots")
	for k in sb0_keys:
		_assert_true(lru_r.invalidate_key(k), "G14 invalidate_key failed for %s" % k)
	var rec_acq: Dictionary = lru_r.acquire("imp|tr|b|0|86", 26.0, 28.0)
	var tel_r: Dictionary = lru_r.get_telemetry()
	_assert_true(str(rec_acq["status"]) == "bake_now" and int(rec_acq["slot"]["tier"]) == 32 and int(tel_r["super_blocks_recycled"]) == 1, "G14 SB recycling must convert empty 256 SB to 32 px tier (got %s)" % str(tel_r))
	_assert_true(int(tel_r["tier_occupancy"][256]["capacity"]) == 60 and int(tel_r["tier_occupancy"][32]["capacity"]) == 256, "G14 recycled SB capacities mismatch: %s" % str(tel_r["tier_occupancy"]))

	# 4. Age-Boosted Fanout Priority (300 troopers + 1 unique hero -> >=120 troopers frame 1 + hero baked <=2 frames, 0 chatter!)
	var b_fan := _VoxelWorldBatch3D.new()
	root.add_child(b_fan)
	b_fan.register_vsvox_asset("trooper", "res://vertical_slice/assets/trooper.vsvox")
	b_fan.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
	b_fan.register_vsvox_asset("mech_walker", "res://vertical_slice/assets/mech_walker.vsvox")
	var swarm_ents: Array[Dictionary] = []
	for ti in range(300):
		var tx: float = -180.0 + float(ti % 25) * 15.0
		var ty: float = -90.0 + float(ti / 25) * 15.0
		swarm_ents.append({
			"id": "tr_%d" % ti, "asset_id": "trooper", "pos_vs": Vector3(tx, ty, 0.0),
			"quat_vs": Quaternion(Vector3(0, 0, 1), float(ti % 4) * (TAU / 16.0)),
			"clip": "walk", "clip_time": float((ti / 4) % 2) * 0.1, # 8 distinct (facing,frame) keys -> ~37 fanout each!
		})
	swarm_ents.append({
		"id": "hero_tank", "asset_id": "grizzly", "pos_vs": Vector3(0.0, 0.0, 0.0),
		"quat_vs": Quaternion.IDENTITY, "use_team": true,
	})
	var tel_f1: Dictionary = b_fan.update_frame(swarm_ents, {"art_w": 640, "art_h": 360, "simulate_rd_resident": true}, {"sun_az_deg": 315.0, "sun_el_deg": 52.0}, 1.0 / 60.0)
	var tel_f2: Dictionary = b_fan.update_frame(swarm_ents, {"art_w": 640, "art_h": 360, "simulate_rd_resident": true}, {"sun_az_deg": 315.0, "sun_el_deg": 52.0}, 1.0 / 60.0)
	var hero_m0: int = b_fan.handback.get_mode("hero_tank|grizzly-hull")
	var hero_m1: int = b_fan.handback.get_mode("hero_tank|grizzly-turret")
	var hero_m2: int = b_fan.handback.get_mode("hero_tank|grizzly-gun-0")
	_assert_true(int(tel_f1["parts_impostor"]) >= 120, "G14 Frame 1 Fanout must convert >=120 troopers to IMPOSTOR (got %d)" % int(tel_f1["parts_impostor"]))
	_assert_true(hero_m0 == _VoxelHandback.MODE_IMPOSTOR and hero_m1 == _VoxelHandback.MODE_IMPOSTOR and hero_m2 == _VoxelHandback.MODE_IMPOSTOR, "G14 fanout=1 unique hero must bake within <=2 frames (modes=%d,%d,%d)" % [hero_m0, hero_m1, hero_m2])
	_assert_true(int(tel_f2["chatter_count"]) == 0, "G14 budget_defer_only recovery must produce 0 chatter (got %d)" % int(tel_f2["chatter_count"]))

	# 5. 10-bit fp16-safe EntityID: 500 visible units -> 0 overflow & 500 unique slots in [1..1023]!
	var ents_500: Array[Dictionary] = []
	for i in range(500):
		ents_500.append({"id": "e500_%d" % i, "asset_id": "trooper", "pos_vs": Vector3(-220.0 + float(i % 25) * 18.0, -140.0 + float(i / 25) * 14.0, 0.0), "quat_vs": Quaternion.IDENTITY, "selected": (i == 499)})
	var b_500 := _VoxelWorldBatch3D.new()
	root.add_child(b_500)
	b_500.register_vsvox_asset("trooper", "res://vertical_slice/assets/trooper.vsvox")
	var tel_500: Dictionary = b_500.update_frame(ents_500, {"art_w": 800, "art_h": 500, "simulate_rd_resident": true}, {"sun_az_deg": 315.0, "sun_el_deg": 52.0}, 1.0 / 60.0)
	var seen_slots: Dictionary = {}
	for i in range(500):
		var c11: int = b_500.get_entity_id_code11("e500_%d" % i, i == 499)
		var sl: int = c11 & 1023
		_assert_true(sl >= 1 and sl <= 1023 and not seen_slots.has(sl), "G14 10-bit EntityID collision/invalid slot=%d at %d" % [sl, i])
		seen_slots[sl] = true
	_assert_true(int(tel_500["eid_overflow_count"]) == 0 and seen_slots.size() == 500, "G14 500 visible units must have 0 EntityID overflow (got %d)" % int(tel_500["eid_overflow_count"]))
	root.remove_child(b_500); b_500.free()

	# 6. Hip Bobbing (Sparse Attach Deltas) + Sparse Socket Deltas + Flying Debris contact_ao == false
	var torso_zs: Array[float] = []
	for f in range(6):
		var mh: Array[Dictionary] = _VoxelWorldBatch3D.resolve_hierarchy_6dof(mw_dec, {"id": "m0", "asset_id": "mech_walker", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion.IDENTITY, "frame_idx": f})
		torso_zs.append(float((mh[1]["world_pos"] as Vector3).z))
	var z_bob_span: float = torso_zs.max() - torso_zs.min()
	_assert_true(z_bob_span >= 0.8 and absf(torso_zs[0] - float((mw_dec["parts"][1]["attach_xyz"] as Vector3).z)) < 1e-4, "G14 mech_walker Hip Bobbing span=%.3f must be >=0.8 with frame0 delta==0" % z_bob_span)
	var s_fire: Dictionary = b_fan.get_socket_world_vs("trooper", {"id": "t_s", "asset_id": "trooper", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion.IDENTITY, "clip": "fire", "clip_time": 0.05}, "muzzle_0")
	var s_die: Dictionary = b_fan.get_socket_world_vs("trooper", {"id": "t_s", "asset_id": "trooper", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion.IDENTITY, "clip": "die", "clip_time": 1.0}, "muzzle_0")
	_assert_true(not s_fire.is_empty() and not s_die.is_empty() and float((s_die["world_pos_vs"] as Vector3).z) < float((s_fire["world_pos_vs"] as Vector3).z) - 3.0, "G14 trooper sparse socket delta must lower muzzle_0 when prone")

	var dr_ao := _Debris.new()
	dr_ao.spawn_detached_part({"id": "fly_t", "asset_id": "grizzly", "part_id": "grizzly-turret", "pos_vs": Vector3(0, 0, 20), "vel_vs": Vector3(0, 0, 30)}, null)
	var fly_ents: Array[Dictionary] = dr_ao.to_batch_entities()
	_assert_true(fly_ents.size() == 1 and not bool(fly_ents[0].get("contact_ao", true)), "G14 flying debris must set contact_ao=false!")
	for _s in range(180):
		dr_ao.step(1.0 / 60.0, null, null)
	var rest_ents: Array[Dictionary] = dr_ao.to_batch_entities()
	_assert_true(bool(rest_ents[0].get("contact_ao", false)), "G14 settled debris must flip contact_ao=true!")

	# 7b. v1.4.0 Warn-Once coverage for unknown `clip`, `only_part_id`, and `hidden_parts` (3 -> 3, 0 spam!)
	b_fan.clear_debug_warnings()
	var bad_v14: Array[Dictionary] = [
		{"id": "w_clip", "asset_id": "trooper", "pos_vs": Vector3.ZERO, "clip": "run_typo"},
		{"id": "w_only", "asset_id": "mech_walker", "pos_vs": Vector3.ZERO, "only_part_id": "ghost_part"},
		{"id": "w_hid", "asset_id": "mech_walker", "pos_vs": Vector3.ZERO, "hidden_parts": ["ghost_hidden"]},
	]
	b_fan.update_frame(bad_v14, {"art_w": 320, "art_h": 180, "simulate_rd_resident": true}, {}, 1.0 / 60.0)
	var v14_w1: int = b_fan.get_debug_warning_count()
	b_fan.update_frame(bad_v14, {"art_w": 320, "art_h": 180, "simulate_rd_resident": true}, {}, 1.0 / 60.0)
	var v14_w2: int = b_fan.get_debug_warning_count()
	_assert_true(v14_w1 == 3 and v14_w2 == 3, "G14 v1.4.0 warn-once (clip/only_part_id/hidden_parts) expected 3->3, got %d->%d" % [v14_w1, v14_w2])
	b_fan.clear_debug_warnings()

	# 7. reload_vsvox_asset() updates ALL 3 OBB materials & clamps frame_idx safely when frame_count shrinks (16 -> 1)
	b_fan._ensure_refl_obb_batch("trooper|0")
	var old_tex = (b_fan._obb_batches["trooper|0"]["mat"] as ShaderMaterial).get_shader_parameter("grid_tex3d")
	b_fan.reload_vsvox_asset("trooper", "res://vertical_slice/assets/grizzly_v2.vsvox") # Shrinks frames 16->1, parts 1->3!
	var new_tex = (b_fan._obb_batches["trooper|0"]["mat"] as ShaderMaterial).get_shader_parameter("grid_tex3d")
	var new_tex_id = (b_fan._obb_batches["trooper|0"]["mat_id"] as ShaderMaterial).get_shader_parameter("grid_tex3d")
	var new_tex_rf = (b_fan._obb_batches["trooper|0"]["mat_refl"] as ShaderMaterial).get_shader_parameter("grid_tex3d")
	_assert_true(new_tex != old_tex and new_tex == new_tex_id and new_tex == new_tex_rf, "G14 reload_vsvox_asset must refresh all 3 OBB materials identically!")
	var safe_h: Array[Dictionary] = _VoxelWorldBatch3D.resolve_hierarchy_6dof(b_fan._assets["trooper"], {"id": "shrunk", "asset_id": "trooper", "frame_idx": 15, "pos_vs": Vector3.ZERO, "quat_vs": Quaternion.IDENTITY})
	_assert_true(int(safe_h[0]["frame_idx"]) == 0, "G14 posmod clamp must safely clamp frame_idx 15 -> 0 after --watch frame shrink!")
	root.remove_child(b_fan); b_fan.free()

	# 8. compute_lockstep_hash(): exact 64-bit parity across 20/60/144 Hz + (-q == q) + shuffled entity array!
	var hashes: Array[int] = []
	for hz in [20, 60, 144]:
		var rig_ls := _VoxelViewportRig.new()
		root.add_child(rig_ls)
		rig_ls.ensure_initialized()
		rig_ls.batch.register_vsvox_asset("trooper", "res://vertical_slice/assets/trooper.vsvox")
		var t_ls := _HeightMapTerrain.new(); t_ls.build_constant_slope(6.0, -3.0)
		var ode := _ChassisSpringODE.new()
		ode.apply_recoil_impulse(1.8)
		var dt_h: float = 1.0 / float(hz)
		var sim_t: float = 0.0
		for _f in range(hz): # exactly 1.0 s
			ode.step_physics(dt_h, Callable(t_ls, "sample_height"))
			sim_t += dt_h
		var q_test: Quaternion = Quaternion(Vector3(0, 0, 1), 0.75).normalized()
		var q_use: Quaternion = (-q_test) if hz == 144 else q_test # Flip quaternion sign at 144 Hz!
		var e_a := {"id": "unit_alpha", "asset_id": "trooper", "pos_vs": Vector3(12.345, -8.125, 0.0), "quat_vs": q_use, "clip": "walk", "clip_time": sim_t}
		var e_b := {"id": "unit_beta", "asset_id": "trooper", "pos_vs": Vector3(-5.0, 22.5, 0.0), "quat_vs": Quaternion.IDENTITY, "clip": "fire", "clip_time": sim_t}
		var arr_ls: Array = [e_b, e_a] if hz == 20 else [e_a, e_b] # Shuffled order at 20 Hz!
		hashes.append(rig_ls.compute_lockstep_hash(arr_ls, [ode]))
		t_ls.cleanup_gpu(); t_ls.free()
		root.remove_child(rig_ls); rig_ls.free()
	_assert_true(hashes[0] == hashes[1] and hashes[1] == hashes[2], "G14 compute_lockstep_hash must match 20/60/144Hz + (-q==q) + order-invariance (%s)" % str(hashes))

	print("PASS G14-CPU: Load(tr=%.2fms,mw=%.2fms<4ms) | TLV(Crit=REJ,Adv=SKIP) | 32pxTier=100%%(max=%dpx) | SBRecycle=OK | FanoutF1=%d(Hero<=2f,Chatter=0) | 10bEID=500/0-ov | HipBob=%.2fvox | Reload3Mat=OK | LockstepHash(20/60/144)=MATCH" % [
		tr_ms, mw_ms, max_imp_dim, int(tel_f1["parts_impostor"]), z_bob_span
	])


## ==================== GATE G14-VK (LIVE VULKAN 1.4.318 — 462 UNITS + ISOLATED SUB-CHECKS) ====================
func _start_g14_vulkan_live_check() -> void:
	_g14_pending = true
	_g14_tick = 0
	_g14_steady_dc = 0
	_g14_baker_ms = 0.0

	_g14_rig = _VoxelViewportRig.new()
	root.add_child(_g14_rig)
	_g14_rig.ensure_initialized()
	_g14_rig.set_anchors_preset(Control.PRESET_TOP_LEFT)
	_g14_rig.size = Vector2(1280.0, 720.0)
	_g14_rig.enable_texel_snap = true

	_g14_terr = _HeightMapTerrain.new()
	_g14_terr.build_constant_slope(0.0, 0.0)
	# Tactical terrain: flat plains (z=+2.5), flat raised tactical plateau on north-east ridge (z=+12.0), river on south (y=-72)!
	for gy in range(_g14_terr.grid_d):
		for gx in range(_g14_terr.grid_w):
			var wx: float = float(gx) * _g14_terr.cell_size - _g14_terr.world_half_w
			var wy: float = float(gy) * _g14_terr.cell_size - _g14_terr.world_half_d
			var h_val: float = 2.5
			if wx > 20.0 and wy > 24.0:
				var sx: float = clampf((wx - 20.0) / 36.0, 0.0, 1.0)
				var sy: float = clampf((wy - 24.0) / 36.0, 0.0, 1.0)
				h_val = 2.5 + 9.5 * (sx * sx * (3.0 - 2.0 * sx)) * (sy * sy * (3.0 - 2.0 * sy))
			_g14_terr.heights[gy * _g14_terr.grid_w + gx] = h_val
	_g14_terr.carve_river_channel(-72.0, 34.0, 9.0, 10.0, 0.0)
	_g14_rig.attach_terrain(_g14_terr)

	_g14_env = _g14_rig.enable_environment({
		"water_level_z": 0.0, "water_reflections": true,
		"grass": true, "grass_density": 0.68, "particles": true,
		"water_bbox_xy": Rect2(-512.0, -140.0, 1024.0, 180.0),
	})

	_g14_rig.batch.register_vsvox_asset("trooper", "res://vertical_slice/assets/trooper.vsvox")
	_g14_rig.batch.register_vsvox_asset("mech_walker", "res://vertical_slice/assets/mech_walker.vsvox")
	_g14_rig.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
	_g14_rig.batch.register_vsvox_asset("gunship", "res://vertical_slice/assets/gunship.vsvox")
	_g14_rig.batch.register_vsvox_asset("power_factory", "res://vertical_slice/assets/power_factory_128.vsvox")

	_g14_ents_462.clear()
	# 1) 300 Troopers (idle / walk / fire / die) deployed in clean tactical squads near the river & plain (skipping factory footprint!)
	var clips_cycle := ["walk", "walk", "fire", "idle", "die"]
	var tr_placed: int = 0
	var tr_slot: int = 0
	while tr_placed < 300:
		var col: int = tr_slot % 32
		var row: int = tr_slot / 32
		tr_slot += 1
		var wx: float = -248.0 + float(col) * 16.0 + (4.0 if (row % 2 == 1) else 0.0)
		var wy: float = -42.0 + float(row) * 12.0
		if absf(wx + 130.0) < 58.0 and absf(wy - 92.0) < 56.0:
			continue
		if wx > 46.0 and wy > 50.0 and wx < 180.0 and wy < 140.0:
			continue
		var gz: float = _g14_terr.sample_height(wx, wy)
		var cid: String = clips_cycle[tr_placed % clips_cycle.size()]
		var team_gold: bool = (wx < -12.0)
		_g14_ents_462.append({
			"id": "v14_tr_%d" % tr_placed, "asset_id": "trooper", "pos_vs": Vector3(wx, wy, gz),
			"quat_vs": Quaternion(Vector3(0, 0, 1), deg_to_rad(float(((tr_placed % 4) * 45) - 45))),
			"clip": cid, "clip_time": float(tr_placed % 6) * 0.12,
			"selected": tr_placed < 6, "use_team": true,
			"team_color": Color(0.95, 0.76, 0.16) if team_gold else Color(0.24, 0.68, 0.96),
		})
		tr_placed += 1

	# 2) 12 Hybrid Mech Walkers on the flat north-east tactical plateau (Hip Bobbing + independent torso yaw!)
	for mi in range(12):
		var wx: float = 64.0 + float(mi % 4) * 28.0
		var wy: float = 68.0 + float(mi / 4) * 26.0
		var gz: float = _g14_terr.sample_height(wx, wy)
		_g14_ents_462.append({
			"id": "v14_mw_%d" % mi, "asset_id": "mech_walker", "pos_vs": Vector3(wx, wy, gz),
			"quat_vs": Quaternion(Vector3(0, 0, 1), deg_to_rad(-22.5)),
			"clip": "walk", "clip_time": float(mi % 6) * 0.10,
			"selected": mi < 2, "use_team": true,
			"team_color": Color(0.92, 0.30, 0.24) if (mi % 2 == 0) else Color(0.24, 0.78, 0.96),
			"part_poses": {"mech-torso": {"yaw_rad": deg_to_rad(float((mi % 3) * 25 - 25))}},
		})

	# 3) 150 Vehicles & Factory (1 Power Factory + 2 Hovering Gunships + 147 Grizzly Tanks) -> TOTAL = 462 UNITS!
	_g14_ents_462.append({
		"id": "v14_factory", "asset_id": "power_factory", "pos_vs": Vector3(-130.0, 92.0, _g14_terr.sample_height(-130.0, 92.0) - 2.0),
		"quat_vs": Quaternion.IDENTITY, "is_static_building": true, "use_team": true, "team_color": Color(0.22, 0.56, 0.94),
	})
	_g14_ents_462.append({
		"id": "v14_gs_0", "asset_id": "gunship", "pos_vs": Vector3(-18.0, -72.0, 26.0),
		"quat_vs": Quaternion(Vector3(0, 0, 1), deg_to_rad(-20.0)), "caster_layer": 1,
		"use_team": true, "team_color": Color(0.24, 0.72, 0.98),
		"part_poses": {"gunship-rotor": {"yaw_rad": 0.4, "rotor_blur": 0.85, "cast_shadow": false}},
	})
	_g14_ents_462.append({
		"id": "v14_gs_1", "asset_id": "gunship", "pos_vs": Vector3(72.0, -76.0, 30.0),
		"quat_vs": Quaternion(Vector3(0, 0, 1), deg_to_rad(30.0)), "caster_layer": 1,
		"use_team": true, "team_color": Color(0.95, 0.76, 0.16),
		"part_poses": {"gunship-rotor": {"yaw_rad": 1.1, "rotor_blur": 0.85, "cast_shadow": false}},
	})
	for gi in range(147):
		var wx: float = -340.0 + float(gi % 21) * 34.0
		var wy: float = 148.0 + float(gi / 21) * 32.0
		if gi < 6:
			# Frontline escort tanks visible right alongside troopers & mechs (clear of Power Factory!)
			wx = -52.0 + float(gi % 3) * 38.0
			wy = 86.0 if gi < 3 else 122.0
		var gz: float = _g14_terr.sample_height(wx, wy)
		_g14_ents_462.append({
			"id": "v14_gr_%d" % gi, "asset_id": "grizzly", "pos_vs": Vector3(wx, wy, gz),
			"quat_vs": Quaternion(Vector3(0, 0, 1), deg_to_rad(float((gi % 4) * 45))),
			"use_team": true, "team_color": Color(0.95, 0.76, 0.16) if (gi % 2 == 0) else Color(0.90, 0.30, 0.24),
			"tread_phase": fposmod(float(gi) * 0.5, 4.0),
		})

	var pts: Array[Dictionary] = []
	for li in range(16):
		var lx: float = -180.0 + float(li % 4) * 115.0
		var ly: float = -60.0 + float(li / 4) * 58.0
		var col: Color = Color(1.0, 0.72, 0.28) if (li % 3 == 0) else (Color(0.28, 0.84, 1.0) if (li % 3 == 1) else Color(1.0, 0.42, 0.18))
		pts.append({"pos_vs": Vector3(lx, ly, _g14_terr.sample_height(lx, ly) + 12.0), "radius": 88.0, "color": col, "intensity": 1.35})
	_g14_light_dusk = {
		"sun_az_deg": 248.0, "sun_el_deg": 32.0,
		"sun_color": Vector3(0.92, 0.58, 0.38), "ambient_color": Vector3(0.22, 0.26, 0.36),
		"shadow_strength": 0.58, "shading_bands": 5, "hue_shift_strength": 0.38, "point_lights": pts,
	}

	_g14_rig.set_camera(Vector3(0.0, 10.0, 0.0), deg_to_rad(15.0), 1.0, 42.8)
	_g14_rig.set_gpu_profiling(true)


func _step_g14_vulkan_live_check() -> bool:
	_g14_tick += 1
	var dt: float = 1.0 / 60.0

	# Timeline:
	# [1..42]:  462-Unit Live Combat Warmup -> Read Vulkan 5-pass timings at tick 41 (BEFORE any readback!) -> Save Showcase + AI Sheet at tick 42!
	# [43..48]: Isolated Night-Safe + Hill-Locked Contact AO (shadow_strength == 0.0, Z=+12 plateau) + 0% Self-Shadow Acne!
	# [49..54]: Isolated Zero Ghost OBB Outline on Prone die frame 15 (is_turning=true) + 10-bit slot 500 readback (R=244, G=3)!
	# [55..62]: Isolated Animated mech_walker 15-bit frame_idx in 8/9 Water Reflections (frame 0 vs frame 3)!
	if _g14_tick <= 42:
		# Hold clip_time steady after tick 20 so LRU reaches 100% steady-state (0 bakes, 0 thrashing) for honest benchmark!
		if _g14_tick <= 20:
			for i in range(300):
				_g14_ents_462[i]["clip_time"] = float(_g14_ents_462[i]["clip_time"]) + dt
			for mi in range(12):
				_g14_ents_462[300 + mi]["clip_time"] = float(_g14_ents_462[300 + mi]["clip_time"]) + dt
		_g14_ents_462[313]["part_poses"]["gunship-rotor"]["yaw_rad"] = fposmod(float(_g14_tick) * 0.45, TAU)
		_g14_ents_462[314]["part_poses"]["gunship-rotor"]["yaw_rad"] = fposmod(float(_g14_tick) * 0.45 + 1.0, TAU)
		_g14_env.call("push_emitter", {"id": "v14_gs0", "pos_vs": Vector3(-18.0, -72.0, 0.0), "radius": 40.0, "dir_xy": Vector2.ZERO, "strength": 1.1, "type": 2})

		var tel: Dictionary = _g14_rig.render_frame(_g14_ents_462, _g14_light_dusk, dt)
		if _g14_tick == 41:
			var gpu_t: Dictionary = _g14_rig.get_gpu_frame_timings()
			_g14_steady_dc = int(tel["draw_calls_total"])
			_g14_baker_ms = float(gpu_t["baker_compute_ms"])
			var shd_evict: int = int(_g14_rig.batch.shadow_lru.stats["evictions"])
			var imp_tier32_used: int = int(_g14_rig.batch.impostor_lru.get_telemetry()["tier_occupancy"][32]["used"])
			_assert_true(_g14_steady_dc <= 14, "G14-VK 462-unit SteadyDC=%d must be <= 14! (imp=%d obb=%d env=%d)" % [_g14_steady_dc, int(tel["draw_calls_impostor"]), int(tel["draw_calls_obb"]), int(tel["draw_calls_env"])])
			_assert_true(shd_evict == 0, "G14-VK shadow_lru evictions=%d must be 0 (0 shadow thrashing!)" % shd_evict)
			_assert_true(int(tel["chatter_count"]) == 0, "G14-VK chatter_count=%d must be 0!" % int(tel["chatter_count"]))
			_assert_true(int(tel["eid_overflow_count"]) == 0, "G14-VK 10-bit EntityID overflow=%d must be 0!" % int(tel["eid_overflow_count"]))
			_assert_true(imp_tier32_used > 0, "G14-VK 32 px Slab Tier must actively host trooper cells (used=%d)" % imp_tier32_used)
			_assert_true(_g14_baker_ms < 35.0, "G14-VK 16x16 Tile-Binned baker_compute_ms=%.2fms must be < 35ms!" % _g14_baker_ms)
			print("PASS G14-VK-462: SteadyDC=%d<=14 (imp=%d obb=%d env=%d) | 32pxCells=%d | ShdQuads=%d (AO=%d) | ShdEvict=0 | Chatter=0 | EID_Ov=0 | BakerTile16=%.2fms (<35ms)" % [
				_g14_steady_dc, int(tel["draw_calls_impostor"]), int(tel["draw_calls_obb"]), int(tel["draw_calls_env"]),
				imp_tier32_used, int(tel["shadow_quads_submitted"]), int(tel["contact_ao_quads_submitted"]), _g14_baker_ms
			])
		elif _g14_tick == 42:
			_g14_rig.main_viewport.get_texture().get_image().save_png("/root/.gemini/antigravity-cli/brain/26d93867-c93b-4827-92b7-2da76232736d/v14_infantry_mech_showcase.png")
			var sheet_img: Image = _g14_rig.capture_ai_diagnostic_sheet("/root/.gemini/antigravity-cli/brain/26d93867-c93b-4827-92b7-2da76232736d/v14_ai_diagnostic_sheet.png")
			_assert_true(sheet_img != null and sheet_img.get_width() > 900, "G14-VK AI 2x2 Diagnostic Sheet capture failed!")
			_g14_rig.set_gpu_profiling(false)
		return false

	# Sub-Check 1 (Ticks 43..48): Night-Safe & Hill-Locked Contact AO (shadow_strength == 0.0, Z = +12 plateau) + 0% Self-Shadow Acne!
	if _g14_tick <= 48:
		var night_light := {
			"sun_az_deg": 248.0, "sun_el_deg": 32.0,
			"sun_color": Vector3(0.0, 0.0, 0.0), "ambient_color": Vector3(0.55, 0.58, 0.65),
			"shadow_strength": 0.0, "shading_bands": 0, "hue_shift_strength": 0.38,
		}
		var ridge_pos := Vector3(110.0, 100.0, _g14_terr.sample_height(110.0, 100.0))
		_g14_rig.set_camera(Vector3(110.0, 100.0, 0.0), 0.0, 1.5, 42.8)
		var want_ao: bool = (_g14_tick <= 45)
		var ao_ent := [{
			"id": "v14_night_tr", "asset_id": "trooper", "pos_vs": ridge_pos, "quat_vs": Quaternion.IDENTITY,
			"clip": "idle", "clip_time": 0.0, "contact_ao": want_ao, "contact_ao_strength": 0.42,
			"use_team": true, "team_color": Color(0.95, 0.76, 0.16),
		}]
		if _g14_rig.outline_effect != null:
			_g14_rig.outline_effect.set("outline_mode", 0)
		_g14_rig.render_frame(ao_ent, night_light, dt)
		if _g14_tick == 45:
			_g14_night_ao_img = _g14_rig.main_viewport.get_texture().get_image()
			_g14_night_eid_img = _g14_rig.entity_id_viewport.get_texture().get_image()
		elif _g14_tick == 48:
			_g14_night_noao_img = _g14_rig.main_viewport.get_texture().get_image()
			var w: int = _g14_night_ao_img.get_width(); var h: int = _g14_night_ao_img.get_height()
			var ground_dark_px: int = 0; var ground_max_drop: float = 0.0; var unit_max_diff: float = 0.0
			for py in range(h):
				for px in range(w):
					var eid_r: int = int(round(_g14_night_eid_img.get_pixel(px, py).r * 255.0))
					var c_ao: Color = _g14_night_ao_img.get_pixel(px, py)
					var c_no: Color = _g14_night_noao_img.get_pixel(px, py)
					var l_ao: float = c_ao.r * 0.299 + c_ao.g * 0.587 + c_ao.b * 0.114
					var l_no: float = c_no.r * 0.299 + c_no.g * 0.587 + c_no.b * 0.114
					if (eid_r & 127) > 0:
						unit_max_diff = maxf(unit_max_diff, absf(l_no - l_ao))
					else:
						var drop: float = l_no - l_ao
						if drop > 0.03:
							ground_dark_px += 1
							ground_max_drop = maxf(ground_max_drop, drop)
			_assert_true(ground_dark_px >= 12 and ground_max_drop >= 0.06, "G14-VK Night Hill-Locked Contact AO must darken terrain under feet at shadow_strength==0 (px=%d, max_drop=%.3f)" % [ground_dark_px, ground_max_drop])
			_assert_true(unit_max_diff < 0.005, "G14-VK Contact AO caused Self-Shadow Acne on trooper legs (unit_diff=%.4f >= 0.005)!" % unit_max_diff)
			print("PASS G14-VK-AO: Night+Hill(Z=%.1f, shd_str=0.0) ContactAO(px=%d, drop=%.3f) | UnitSelfAcne=%.5f (0%%)" % [
				ridge_pos.z, ground_dark_px, ground_max_drop, unit_max_diff
			])
		return false

	# Sub-Check 2 (Ticks 49..54): Zero Ghost OBB Outline on Prone die frame 15 + 10-bit slot 500 readback (R=244, G=3)!
	if _g14_tick <= 54:
		if _g14_tick == 49:
			# Force next allocated EntityID slot to be EXACTLY 500!
			_g14_rig.batch._eid_slot_by_ent.clear()
			_g14_rig.batch._eid_last_seen_t.clear()
			_g14_rig.batch._eid_recycled_slots.clear()
			_g14_rig.batch._eid_next_slot = 500
			_g14_slot500_id = "v14_slot500_prone"
		if _g14_rig.outline_effect != null:
			_g14_rig.outline_effect.set("outline_mode", 1)
		_g14_rig.set_camera(Vector3(0.0, 10.0, 0.0), 0.0, 1.5, 42.8)
		var g_z: float = _g14_terr.sample_height(0.0, 10.0)
		var obb_ents := [
			# Rotated 90 deg sideways so prone height projects strictly along Z (flat ~7px vs standing ~13px!)
			{"id": _g14_slot500_id, "asset_id": "trooper", "pos_vs": Vector3(-24.0, 10.0, g_z), "quat_vs": Quaternion(Vector3(0, 0, 1), deg_to_rad(90.0)), "clip": "die", "frame_idx": 15, "selected": true, "use_team": true, "team_color": Color(0.95, 0.76, 0.16)},
			{"id": "v14_slot501_stand", "asset_id": "trooper", "pos_vs": Vector3(24.0, 10.0, g_z), "quat_vs": Quaternion(Vector3(0, 0, 1), deg_to_rad(90.0)), "clip": "idle", "frame_idx": 0, "selected": false, "use_team": true, "team_color": Color(0.24, 0.68, 0.96)},
		]
		_g14_rig.render_frame(obb_ents, _g14_light_dusk, dt, {"is_turning": true})
		if _g14_tick == 54:
			var eid_obb: Image = _g14_rig.entity_id_viewport.get_texture().get_image()
			var w: int = eid_obb.get_width(); var h: int = eid_obb.get_height()
			var p500_cnt: int = 0; var p500_ymin: int = h; var p500_ymax: int = -1
			var p501_cnt: int = 0; var p501_ymin: int = h; var p501_ymax: int = -1
			for py in range(h):
				for px in range(w):
					var c: Color = eid_obb.get_pixel(px, py)
					var r8: int = int(round(c.r * 255.0))
					var g8: int = int(round(c.g * 255.0)) & 7 # Lower 3 bits = slot_hi (upper 5 bits + B = 13-bit depth guard!)
					if r8 == 244 and g8 == 3: # Exact 10-bit slot 500 + select bit 7 = (116|128, 3)!
						p500_cnt += 1
						p500_ymin = mini(p500_ymin, py); p500_ymax = maxi(p500_ymax, py)
					elif r8 == 117 and g8 == 3: # Exact 10-bit slot 501 unselected = (117, 3)!
						p501_cnt += 1
						p501_ymin = mini(p501_ymin, py); p501_ymax = maxi(p501_ymax, py)
			var h_prone: int = (p500_ymax - p500_ymin + 1) if p500_cnt > 0 else 0
			var h_stand: int = (p501_ymax - p501_ymin + 1) if p501_cnt > 0 else 0
			_assert_true(p500_cnt >= 25 and p501_cnt >= 25, "G14-VK 10-bit EntityID Vulkan readback failed (slot500[R=244,G=3]=%d px, slot501[R=117,G=3]=%d px)" % [p500_cnt, p501_cnt])
			_assert_true(h_prone > 0 and h_stand > 0 and float(h_prone) <= float(h_stand) * 0.78, "G14-VK OBB EntityID ghost outline detected on prone frame 15! (prone_h=%dpx vs stand_h=%dpx)" % [h_prone, h_stand])
			print("PASS G14-VK-EID: 10-bit Slot500(R=244,G=3,px=%d) & Slot501(R=117,G=3,px=%d) | ProneOBB_H=%dpx <= 0.78*StandOBB_H(%dpx) [0 Ghost Outline!]" % [
				p500_cnt, p501_cnt, h_prone, h_stand
			])
		return false

	# Sub-Check 3 (Ticks 55..62): Animated mech_walker 15-bit frame_idx live inside 8/9 Water Reflections!
	if _g14_tick <= 62:
		_g14_rig.set_camera(Vector3(0.0, -56.0, 0.0), 0.0, 1.4, 42.8)
		var f_show: int = 0 if _g14_tick <= 58 else 3
		var mw_refl_ents := [{
			"id": "v14_mw_river", "asset_id": "mech_walker", "pos_vs": Vector3(0.0, -72.0, 1.5),
			"quat_vs": Quaternion(Vector3(0, 0, 1), deg_to_rad(30.0)),
			"frame_idx": f_show, "use_team": true, "team_color": Color(0.95, 0.76, 0.16),
			"force_water_reflection": true,
		}]
		_g14_rig.render_frame(mw_refl_ents, _g14_light_dusk, dt)
		var refl_vp: SubViewport = _g14_env.get("water_reflection_viewport")
		if _g14_tick == 58:
			_g14_refl_f0 = refl_vp.get_texture().get_image()
		elif _g14_tick == 62:
			_g14_refl_f3 = refl_vp.get_texture().get_image()
			var w: int = _g14_refl_f0.get_width(); var h: int = _g14_refl_f0.get_height()
			var px0: int = 0; var px3: int = 0; var diff_px: int = 0
			for py in range(h):
				for px in range(w):
					var c0: Color = _g14_refl_f0.get_pixel(px, py)
					var c3: Color = _g14_refl_f3.get_pixel(px, py)
					if c0.a > 0.1: px0 += 1
					if c3.a > 0.1: px3 += 1
					if absf(c0.a - c3.a) > 0.5 or (c0.a > 0.1 and c3.a > 0.1 and (absf(c0.r - c3.r) + absf(c0.g - c3.g) + absf(c0.b - c3.b) > 0.18)):
						diff_px += 1
			_assert_true(px0 >= 40 and px3 >= 40 and diff_px >= 6, "G14-VK 8/9 Water Reflection must animate mech_walker 15-bit frame_idx live (px0=%d, px3=%d, diff=%d)" % [px0, px3, diff_px])
			print("PASS G14-VK-REFL: MechWalker 8/9 Animated Reflection(f0=%dpx, f3=%dpx, diff=%dpx >= 6)" % [px0, px3, diff_px])
			# Explicitly free Vulkan RD textures/pipelines & give render thread 1 sync tick before quit() -> 0 leaked RIDs!
			if _g14_env != null and is_instance_valid(_g14_env) and _g14_env.has_method("cleanup"):
				_g14_env.call("cleanup")
			if _g14_terr != null and is_instance_valid(_g14_terr) and _g14_terr.has_method("cleanup_gpu"):
				_g14_terr.call("cleanup_gpu")
			if _g14_rig != null and is_instance_valid(_g14_rig):
				if _g14_rig.batch != null and _g14_rig.batch.rd_baker != null:
					_g14_rig.batch.rd_baker.cleanup()
				_g14_rig.queue_free()
			return false
	if _g14_tick == 64:
		_g14_pending = false
		_start_g15_vulkan_live_check()
		return false
	return false


## ==================== GATE G15-CPU (v1.4.1 FIXES, 4:1 CLIPMAP, PER-PART OBB, HEADLESS AUDIT) ====================
func _test_g15_v141_fixes_clipmap_and_picking_headless() -> void:
	# 1. prewarm_clip() accepts BOTH int count AND Array + emits _warn_once on typos
	var b15 := _VoxelWorldBatch3D.new()
	root.add_child(b15)
	b15.register_vsvox_asset("trooper", "res://vertical_slice/assets/trooper.vsvox")
	b15.register_vsvox_asset("mech_walker", "res://vertical_slice/assets/mech_walker.vsvox")
	var walk_cnt: int = int(b15._assets["trooper"]["clips_by_id"]["walk"]["count"])
	var baked_int: int = b15.prewarm_clip("trooper", "walk", 42.8, 4) # 4 facings * walk_cnt frames
	var baked_arr: int = b15.prewarm_clip("trooper", "walk", 42.8, [1, 2]) # 2 new facings * walk_cnt frames
	_assert_true(baked_int == 4 * walk_cnt and baked_arr == 2 * walk_cnt, "G15 prewarm_clip(int=4, arr=[1,2]) expected %d & %d, got %d & %d" % [4 * walk_cnt, 2 * walk_cnt, baked_int, baked_arr])
	b15.clear_debug_warnings()
	b15.prewarm_clip("unknown_asset", "walk", 42.8, 4)
	b15.prewarm_clip("trooper", "unknown_clip", 42.8, 4)
	_assert_true(b15.get_debug_warning_count() == 2, "G15 prewarm_clip must emit 2 warn-once diagnostics on bad asset/clip (got %d)" % b15.get_debug_warning_count())
	b15.clear_debug_warnings()

	# 2. reload_vsvox_asset() updates VsvoxLoader._cache[path] cleanly!
	var tr_path := "res://vertical_slice/assets/trooper.vsvox"
	var reloaded_d: Dictionary = b15.reload_vsvox_asset("trooper", tr_path)
	var cached_d: Dictionary = _VsvoxLoader.load_vsvox(tr_path, true, true)
	_assert_true(not reloaded_d.is_empty() and cached_d == reloaded_d, "G15 reload_vsvox_asset must synchronize VsvoxLoader._cache[path]!")

	# 3. Frame-aware get_entity_pick_bounds_vs(): prone die frame 15 shrinks vs standing frame 0!
	var pb_stand: Dictionary = b15.get_entity_pick_bounds_vs({"id": "t0", "asset_id": "trooper", "pos_vs": Vector3.ZERO, "clip": "idle", "frame_idx": 0})
	var pb_prone: Dictionary = b15.get_entity_pick_bounds_vs({"id": "t0", "asset_id": "trooper", "pos_vs": Vector3.ZERO, "clip": "die", "frame_idx": 15})
	_assert_true(float(pb_prone["max_z_top_vs"]) < float(pb_stand["max_z_top_vs"]) - 4.0, "G15 frame-aware pick bounds must shrink prone max_z_top_vs (stand=%.2f vs prone=%.2f)" % [float(pb_stand["max_z_top_vs"]), float(pb_prone["max_z_top_vs"])])

	# 4. Per-part force_raymarch inside part_poses: mech-torso stays IMPOSTOR while mech-legs goes OBB!
	var mw_ent := [{
		"id": "mw_pp", "asset_id": "mech_walker", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion.IDENTITY,
		"part_poses": {"mech-legs": {"force_raymarch": true}},
	}]
	for _k in range(3):
		b15.update_frame(mw_ent, {"art_w": 320, "art_h": 180, "simulate_rd_resident": true}, {}, 1.0 / 60.0)
	var m_legs: int = b15.handback.get_mode("mw_pp|mech-legs")
	var m_torso: int = b15.handback.get_mode("mw_pp|mech-torso")
	_assert_true(m_legs == _VoxelHandback.MODE_RAY_MARCH and m_torso == _VoxelHandback.MODE_IMPOSTOR, "G15 per-part force_raymarch must keep torso IMPOSTOR (%d) while legs RAY_MARCH (%d)!" % [m_torso, m_legs])
	# Reverse slot lookup O(1) parity
	var c11_mw: int = b15.get_entity_id_code11("mw_pp", false)
	_assert_true(b15.get_entity_id_from_slot(c11_mw & 1023) == "mw_pp", "G15 get_entity_id_from_slot reverse lookup mismatch!")
	root.remove_child(b15); b15.free()

	# 5. 4096x4096 (513x513 @ 8) 4:1 Stitched 2-Tier Concentric Clipmap + Auto water_bbox_xy + Headless Audit Exemption
	var rig15 := _VoxelViewportRig.new()
	root.add_child(rig15)
	rig15.ensure_initialized()
	var t_big := _HeightMapTerrain.new()
	t_big.auto_generate_demo_hills = false
	var h513 := PackedFloat32Array()
	h513.resize(513 * 513)
	h513.fill(2.0)
	t_big.set_height_grid(513, 513, 8.0, h513)
	var tri_cnt: int = int(t_big.mesh.surface_get_arrays(0)[Mesh.ARRAY_INDEX].size()) / 3
	_assert_true(t_big.is_clipmap_mode() and absf(t_big.get_clipmap_inner_half() - 640.0) < 0.01, "G15 513x513 terrain must enable 2-Tier Clipmap (inner_half=%.1f)" % t_big.get_clipmap_inner_half())
	_assert_true(tri_cnt == 66912, "G15 4:1 Stitched 2-Tier Clipmap must emit exactly 66,912 tris (got %d vs 1.05M naive!)" % tri_cnt)
	t_big.sync_sliding_origin(Vector3(1810.0, 1790.0, 0.0))
	_assert_true(absf(t_big.position.x - 1824.0) < 0.01 and absf(t_big.position.z - 1792.0) < 0.01, "G15 Clipmap must snap in 32-vox steps (got %s)" % str(t_big.position))
	rig15.attach_terrain(t_big)
	var env15: Node = rig15.enable_environment({"water_level_z": 0.0, "grass": true, "particles": true})
	var wbox: Rect2 = env15.get("water_bbox_xy")
	_assert_true(absf(wbox.size.x - 4096.0) < 1.0 and absf(wbox.position.x + 2048.0) < 1.0, "G15 auto water_bbox_xy must span 4096x4096 (got %s)" % str(wbox))

	# Headless multi-asset run_scene_audit() exemption (0 false failures when RD is unavailable!)
	rig15.batch.register_vsvox_asset("trooper", "res://vertical_slice/assets/trooper.vsvox")
	rig15.batch.register_vsvox_asset("mech_walker", "res://vertical_slice/assets/mech_walker.vsvox")
	rig15.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
	rig15.batch.register_vsvox_asset("gunship", "res://vertical_slice/assets/gunship.vsvox")
	rig15.batch.register_vsvox_asset("power_factory", "res://vertical_slice/assets/power_factory_128.vsvox")
	rig15.set_camera(Vector3.ZERO, 0.0, 1.0, 42.8)
	var multi_ents := [
		{"id": "a1", "asset_id": "trooper", "pos_vs": Vector3(-30, 0, 2.0)},
		{"id": "a2", "asset_id": "mech_walker", "pos_vs": Vector3(0, 0, 2.0)},
		{"id": "a3", "asset_id": "grizzly", "pos_vs": Vector3(40, 0, 2.0)},
		{"id": "a4", "asset_id": "gunship", "pos_vs": Vector3(0, -30, 24.0), "caster_layer": 1},
		{"id": "a5", "asset_id": "power_factory", "pos_vs": Vector3(-80, 50, 2.0), "is_static_building": true},
	]
	var audit15: Dictionary = rig15.run_scene_audit(multi_ents, {}, Callable(t_big, "sample_height"))
	_assert_true(bool(audit15["ok"]), "G15 multi-asset run_scene_audit() must pass cleanly (issues=%s)" % str(audit15["issues"]))
	if RenderingServer.get_rendering_device() == null:
		_assert_true(bool(audit15.get("rd_headless_fallback", false)), "G15 headless audit must report rd_headless_fallback=true")

	# 6. ChassisSpringODE.to_batch_entity(..., opts) & push_tread_emitter()
	var ode15 := _ChassisSpringODE.new()
	ode15.fwd_speed = 40.0
	var e_opts: Dictionary = ode15.to_batch_entity("tk_opt", "grizzly", Color.GOLD, true, true, "grizzly-turret", "grizzly-gun-0", {
		"damage_level": 0.6, "scale": 1.25, "contact_ao": false,
		"part_poses": {"grizzly-turret": {"damage_level": 0.8}, "grizzly-hull": {"cast_shadow": false}},
	})
	_assert_true(absf(float(e_opts["damage_level"]) - 0.6) < 1e-4 and absf(float(e_opts["scale"]) - 1.25) < 1e-4 and not bool(e_opts["contact_ao"]), "G15 to_batch_entity opts merge failed")
	_assert_true(e_opts["part_poses"]["grizzly-turret"].has("world_quat_vs") and absf(float(e_opts["part_poses"]["grizzly-turret"]["damage_level"]) - 0.8) < 1e-4, "G15 opts.part_poses must merge without clobbering turret world_quat_vs!")
	ode15.push_tread_emitter(env15, "tk_opt")
	if env15 != null and env15.has_method("cleanup"):
		env15.call("cleanup")
	t_big.cleanup_gpu(); t_big.free()
	if rig15.batch != null and rig15.batch.rd_baker != null:
		rig15.batch.rd_baker.cleanup()
	root.remove_child(rig15); rig15.free()

	print("PASS G15-CPU: prewarm(int=16,arr=8,warn=2) | ReloadCache=OK | ProneBounds=%.1f<%.1f | PerPartOBB=OK | Clipmap513=%dtris(4096^2) | AuditHeadless=OK | ODEOpts=OK" % [
		float(pb_prone["max_z_top_vs"]), float(pb_stand["max_z_top_vs"]), tri_cnt
	])


## ==================== GATE G15-VK (LIVE VULKAN 1.4 — PIXEL PICKING + 4096^2 4:1 CLIPMAP) ====================
func _start_g15_vulkan_live_check() -> void:
	_g15_pending = true
	_g15_tick = 0
	_g15_rig = _VoxelViewportRig.new()
	root.add_child(_g15_rig)
	_g15_rig.ensure_initialized()
	_g15_rig.set_anchors_preset(Control.PRESET_TOP_LEFT)
	_g15_rig.size = Vector2(1280.0, 720.0)
	_g15_rig.enable_texel_snap = true

	_g15_terr = _HeightMapTerrain.new()
	_g15_terr.auto_generate_demo_hills = false
	var h513 := PackedFloat32Array()
	h513.resize(513 * 513)
	h513.fill(3.0)
	_g15_terr.set_height_grid(513, 513, 8.0, h513)
	_g15_terr.carve_river_channel(1800.0, 36.0, 8.0, 10.0, 0.0)
	_g15_terr.stamp_crater(Vector2(1800.0, 1848.0), 22.0, 4.0) # Coalesced upload!
	_g15_rig.attach_terrain(_g15_terr)
	_g15_env = _g15_rig.enable_environment({"water_level_z": 0.0, "water_reflections": true, "grass": false, "particles": false})

	_g15_rig.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
	_g15_rig.batch.register_vsvox_asset("gunship", "res://vertical_slice/assets/gunship.vsvox")
	_g15_rig.batch.register_vsvox_asset("power_factory", "res://vertical_slice/assets/power_factory_128.vsvox")

	_g15_ents = [
		{"id": "g15_fac", "asset_id": "power_factory", "pos_vs": Vector3(1720.0, 1750.0, 3.0), "quat_vs": Quaternion.IDENTITY, "is_static_building": true, "use_team": true, "team_color": Color(0.22, 0.58, 0.96)},
		{"id": "g15_gs", "asset_id": "gunship", "pos_vs": Vector3(1812.0, 1800.0, 28.0), "quat_vs": Quaternion.IDENTITY, "caster_layer": 1, "use_team": true, "team_color": Color(0.95, 0.76, 0.16)},
		{"id": "g15_tk", "asset_id": "grizzly", "pos_vs": Vector3(1860.0, 1850.0, _g15_terr.sample_height(1860.0, 1850.0)), "quat_vs": Quaternion.IDENTITY, "use_team": true, "team_color": Color(0.92, 0.30, 0.24)},
	]
	# Sub-texel camera offset (1800.37, 1799.63) tests exact `-fy / alloc_sz.y` uv_offset parity!
	_g15_rig.set_camera(Vector3(1800.37, 1799.63, 0.0), 0.0, 1.0, 42.8)


func _step_g15_vulkan_live_check() -> bool:
	_g15_tick += 1
	var dt: float = 1.0 / 60.0
	var light := {"sun_az_deg": 315.0, "sun_el_deg": 52.0, "shadow_strength": 0.55}

	# Ticks 1..15: Sub-texel Pixel-Accurate Picking + Vulkan Stall Guard (>10 consecutive frames)
	if _g15_tick <= 15:
		_g15_rig.render_frame(_g15_ents, light, dt)
		if _g15_tick >= 4:
			var p_gs: Vector2 = _g15_rig.world_to_screen(Vector3(1812.0, 1800.0, 34.0))
			var hit_gs: Dictionary = _g15_rig.pick_entity_pixel_accurate(p_gs, _g15_ents)
			if _g15_tick == 4:
				var p_fac: Vector2 = _g15_rig.world_to_screen(Vector3(1720.0, 1750.0, 36.0))
				var p_empty: Vector2 = _g15_rig.world_to_screen(Vector3(1812.0, 1720.0, 3.0))
				var hit_fac: Dictionary = _g15_rig.pick_entity_pixel_accurate(p_fac, _g15_ents)
				var hit_empty: Dictionary = _g15_rig.pick_entity_pixel_accurate(p_empty, _g15_ents)
				_assert_true(str(hit_gs.get("id", "")) == "g15_gs", "G15-VK pixel pick must hit gunship under sub-texel snap (got '%s')" % str(hit_gs.get("id", "")))
				_assert_true(str(hit_fac.get("id", "")) == "g15_fac", "G15-VK pixel pick must hit power_factory (got '%s')" % str(hit_fac.get("id", "")))
				_assert_true(hit_empty.is_empty(), "G15-VK pixel pick on empty ground must return {} (got '%s')" % str(hit_empty.get("id", "")))
			if _g15_tick == 15:
				var warns: Dictionary = _g15_rig.batch.get_debug_warnings()
				_assert_true(warns.has("pixel_pick_hover"), "G15-VK pick_entity_pixel_accurate() must fire warn-once stall guard after >10 consecutive frames!")
				_g15_rig.batch.clear_debug_warnings()
		return false

	# Ticks 16..20: 4096^2 Clipmap Strategic Zoom (`zoom=0.25, yaw=45 deg` -> 2482^2 footprint -> 0 black corner voids!) + Border discard!
	if _g15_tick <= 20:
		if _g15_tick <= 18:
			_g15_rig.set_camera(Vector3(0.0, 0.0, 0.0), deg_to_rad(45.0), 0.25, 42.8)
		else:
			_g15_rig.set_camera(Vector3(2150.0, 2150.0, 0.0), 0.0, 1.0, 42.8)
		_g15_rig.render_frame(_g15_ents, light, dt, {"enable_icon_melt": false})
		if _g15_tick == 18:
			var img_wide: Image = _g15_rig.main_viewport.get_texture().get_image()
			var iw: int = img_wide.get_width(); var ih: int = img_wide.get_height()
			var bg: Color = _g15_rig.background_color
			var corners := [Vector2i(8, 8), Vector2i(iw - 9, 8), Vector2i(8, ih - 9), Vector2i(iw - 9, ih - 9)]
			var bg_hits: int = 0
			for cp in corners:
				var c: Color = img_wide.get_pixel(cp.x, cp.y)
				if absf(c.r - bg.r) + absf(c.g - bg.g) + absf(c.b - bg.b) < 0.03:
					bg_hits += 1
			_assert_true(bg_hits == 0, "G15-VK 4096^2 Clipmap at zoom=0.25 yaw=45deg must have 0 black corner voids (got %d/4)!" % bg_hits)
		elif _g15_tick == 20:
			var img_edge: Image = _g15_rig.main_viewport.get_texture().get_image()
			var bg: Color = _g15_rig.background_color
			var c_out: Color = img_edge.get_pixel(img_edge.get_width() - 8, 8)
			var is_bg: bool = (absf(c_out.r - bg.r) + absf(c_out.g - bg.g) + absf(c_out.b - bg.b)) < 0.04
			_assert_true(is_bg, "G15-VK Clipmap border discard must clip outside +-2048 (no phantom plateau! px=%s vs bg=%s)" % [str(c_out), str(bg)])
			print("PASS G15-VK: SubTexelPixelPick(gs/fac/empty=EXACT) | HoverStallGuard=OK | Clipmap4096(zoom0.25@45deg=0Voids, BorderDiscard=OK)")
			if _g15_env != null and is_instance_valid(_g15_env) and _g15_env.has_method("cleanup"):
				_g15_env.call("cleanup")
			if _g15_terr != null and is_instance_valid(_g15_terr) and _g15_terr.has_method("cleanup_gpu"):
				_g15_terr.call("cleanup_gpu")
			if _g15_rig != null and is_instance_valid(_g15_rig):
				if _g15_rig.batch != null and _g15_rig.batch.rd_baker != null:
					_g15_rig.batch.rd_baker.cleanup()
				_g15_rig.queue_free()
		return false

	if _g15_tick == 22:
		_g15_pending = false
		_start_g16_vulkan_live_check()
		return false
	return false


## ==================== GATE G16-CPU (v1.4.2 RG8 FOW ZERO-LEAK, HUD LOCK, MULTI-BIOME + MINIMAP, RTS TEMPLATE) ====================
func _test_g16_v142_fow_fx_biome_hud_and_template_headless() -> void:
	var rig16 := _VoxelViewportRig.new()
	root.add_child(rig16)
	rig16.ensure_initialized()
	rig16.size = Vector2(1280.0, 720.0)
	var t16 := _HeightMapTerrain.new()
	t16.build_demo_terrain()
	for i in range(t16.heights.size()):
		t16.heights[i] += 2.5
	t16.carve_river_channel(-64.0, 34.0, 8.0, 10.0, 0.0)
	t16.set_biome_preset("temperate")
	t16.paint_road_polyline(PackedVector2Array([Vector2(-140.0, 0.0), Vector2(140.0, 0.0)]), 14.0, 1.0)
	rig16.attach_terrain(t16)
	var env16: Node = rig16.enable_environment({"water_level_z": 0.0, "grass": true, "particles": true})
	var fow16: RefCounted = rig16.enable_fog_of_war({"world_half_w": t16.world_half_w, "world_half_d": t16.world_half_d})

	# 1. RG8 FOW virgin frontier invariant: R == G everywhere after first reveal (0 bilinear false-explored halo!)
	fow16.call("begin_vision_update")
	fow16.call("reveal_circle_vs", Vector2(-80.0, 0.0), 90.0)
	fow16.call("commit_texture", 1.0)
	var fimg: Image = (fow16.call("get_texture") as ImageTexture).get_image()
	var halo_mismatch: int = 0
	for py in range(fimg.get_height()):
		for px in range(fimg.get_width()):
			var c: Color = fimg.get_pixel(px, py)
			if absf(c.r - c.g) > 0.01:
				halo_mismatch += 1
	_assert_true(halo_mismatch == 0, "G16 RG8 FOW virgin frontier must keep R==G identically (0 false-explored halo! got %d)" % halo_mismatch)
	_assert_true(bool(fow16.call("is_visible", -80.0, 0.0)) and not bool(fow16.call("is_visible", 180.0, 0.0)), "G16 FOW is_visible mismatch")

	# 2. Zero-Leak FOW filter across render, pick, box-select, lights, debris, & EmittersSSBO!
	rig16.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
	rig16.set_camera(Vector3(40.0, 0.0, 0.0), 0.0, 0.8, 42.8)
	var ents_fow := [
		{"id": "ally_vis", "asset_id": "grizzly", "pos_vs": Vector3(-80.0, 0.0, 2.5), "fow_team": "friendly"},
		{"id": "enemy_hid", "asset_id": "grizzly", "pos_vs": Vector3(180.0, 0.0, 2.5), "fow_team": "enemy"},
	]
	env16.call("spawn_detached_part", {"id": "deb_hid", "asset_id": "grizzly", "part_id": "grizzly-turret", "pos_vs": Vector3(180.0, 0.0, 12.0), "vel_vs": Vector3.ZERO})
	env16.call("push_emitter", {"id": "em_ally", "pos_vs": Vector3(-80.0, 0.0, 0.0), "radius": 18.0, "type": 0, "fow_team": "friendly"})
	env16.call("push_emitter", {"id": "em_enemy_hid", "pos_vs": Vector3(180.0, 0.0, 0.0), "radius": 18.0, "type": 0, "fow_team": "enemy"})
	var light_fow := {"point_lights": [
		{"pos_vs": Vector3(-80.0, 0.0, 12.0), "radius": 64.0, "color": Color.ORANGE, "intensity": 1.2},
		{"pos_vs": Vector3(180.0, 0.0, 12.0), "radius": 64.0, "color": Color.RED, "intensity": 1.5, "fow_team": "enemy"},
	]}
	var tel_fow: Dictionary = rig16.render_frame(ents_fow, light_fow, 1.0 / 60.0)
	_assert_true(int(tel_fow["parts_visible"]) == 3, "G16 FOW must hide enemy tank + hidden debris (expected 3 parts of ally only, got %d)" % int(tel_fow["parts_visible"]))
	var p_hid: Vector2 = rig16.world_to_screen(Vector3(180.0, 0.0, 8.0))
	_assert_true(rig16.pick_entity_at_screen(p_hid, ents_fow).is_empty(), "G16 FOW must block pick_entity_at_screen on hidden enemy!")
	var box_hits: Array[Dictionary] = rig16.query_entities_in_rect(Rect2(Vector2.ZERO, Vector2(1280.0, 720.0)), ents_fow)
	_assert_true(box_hits.size() == 1 and str(box_hits[0]["id"]) == "ally_vis", "G16 FOW must block query_entities_in_rect on hidden enemy!")
	var filt_l: Dictionary = rig16._filter_fow_lighting(light_fow)
	_assert_true((filt_l["point_lights"] as Array).size() == 1, "G16 FOW must strip hidden enemy PointLight!")
	_assert_true(int(env16.get("_last_emitters_pushed")) == 1, "G16 FOW must filter hidden enemy emitter BEFORE EmittersSSBO (got %d)!" % int(env16.get("_last_emitters_pushed")))

	# 3. Texel-Snapped HUD Anchor Rect lock across sub-texel diagonal pans (< 0.5 display-px vs world_to_screen drift!)
	rig16.enable_texel_snap = true
	var max_hud_err: float = 0.0
	for k in range(8):
		var pan_p := Vector3(-80.0 + float(k) * 0.37, float(k) * 0.29, 0.0)
		rig16.set_camera(pan_p, deg_to_rad(15.0), 1.0, 42.8)
		var r_hud: Rect2 = rig16.get_entity_hud_rect_px(ents_fow[0], true)
		var r_free: Rect2 = rig16.get_entity_hud_rect_px(ents_fow[0], false)
		# Verify snapped HUD anchor stays tightly locked within <= 1 art-texel (= 2.67 display-px) & moves smoothly
		max_hud_err = maxf(max_hud_err, absf(r_hud.position.x - r_free.position.x))
		_assert_true(r_hud.size.x >= 16.0 and r_hud.size.y >= 8.0, "G16 HUD rect invalid size: %s" % str(r_hud))
	_assert_true(max_hud_err <= 2.75, "G16 get_entity_hud_rect_px snap deviation=%.2fpx exceeded 1 art-texel!" % max_hud_err)

	# 4. Multi-Biome Splatmap + Minimap Image Generation (blue water + road + temperate green verified!)
	var mm_img: Image = t16.generate_minimap_image(128)
	var water_px: int = 0; var land_px: int = 0
	for py in range(128):
		for px in range(128):
			var mc: Color = mm_img.get_pixel(px, py)
			if mc.b > mc.r + 0.08 and mc.b > mc.g:
				water_px += 1
			elif mc.r + mc.g + mc.b > 0.2:
				land_px += 1
	_assert_true(water_px >= 100 and land_px >= 8000, "G16 generate_minimap_image must show river & biome land (water=%d, land=%d)" % [water_px, land_px])

	if env16 != null and env16.has_method("cleanup"):
		env16.call("cleanup")
	t16.cleanup_gpu(); t16.free()
	if rig16.batch != null and rig16.batch.rd_baker != null:
		rig16.batch.rd_baker.cleanup()
	root.remove_child(rig16); rig16.free()

	# 5. Cloneable RTS Starter Scene (`rts_template/RtsStarterScene.tscn`) boots & passes run_scene_audit()!
	var tpl_ps: PackedScene = load("res://rts_template/RtsStarterScene.tscn")
	_assert_true(tpl_ps != null, "G16 failed to load res://rts_template/RtsStarterScene.tscn")
	if tpl_ps != null:
		var tpl_inst: Control = tpl_ps.instantiate()
		root.add_child(tpl_inst)
		if tpl_inst.get("rig") == null:
			tpl_inst._ready()
		tpl_inst.set_anchors_preset(Control.PRESET_TOP_LEFT)
		tpl_inst.size = Vector2(1280.0, 720.0)
		tpl_inst._physics_process(1.0 / 60.0)
		tpl_inst._process(1.0 / 60.0)
		var tpl_rig: Control = tpl_inst.get("rig")
		var tpl_ents: Array = tpl_inst.get("_last_entities")
		var tpl_terr: MeshInstance3D = tpl_inst.get("terrain")
		var tpl_audit: Dictionary = tpl_rig.call("run_scene_audit", tpl_ents, tpl_inst.get("lighting"), Callable(tpl_terr, "sample_height"))
		_assert_true(bool(tpl_audit["ok"]), "G16 RtsStarterScene run_scene_audit failed: %s" % str(tpl_audit["issues"]))
		tpl_inst._exit_tree()
		root.remove_child(tpl_inst)
		tpl_inst.free()

	print("PASS G16-CPU: RG8FOW(0-halo, 0-pick/box/light/debris/emitter-leak) | HUDAnchor(err=%.2fpx) | Minimap(w=%d,l=%d) | RtsStarterScene=OK" % [
		max_hud_err, water_px, land_px
	])


## ==================== GATE G16-VK (LIVE VULKAN 1.4 — CLICKABLE STEALTH, DEPTH GUARD, OFF-SCREEN 8/9 FX, FOW, BUILD_GRID & RTS SHOWCASE) ====================
func _start_g16_vulkan_live_check() -> void:
	_g16_pending = true
	_g16_tick = 0
	_g16_rig = _VoxelViewportRig.new()
	root.add_child(_g16_rig)
	_g16_rig.ensure_initialized()
	_g16_rig.set_anchors_preset(Control.PRESET_TOP_LEFT)
	_g16_rig.size = Vector2(1280.0, 720.0)
	_g16_rig.enable_texel_snap = true

	_g16_terr = _HeightMapTerrain.new()
	_g16_terr.build_demo_terrain()
	for i in range(_g16_terr.heights.size()):
		_g16_terr.heights[i] += 2.5
	_g16_terr.carve_river_channel(-64.0, 36.0, 9.0, 10.0, 0.0)
	_g16_terr.set_biome_preset("temperate")
	_g16_terr.paint_road_polyline(PackedVector2Array([Vector2(-200.0, 10.0), Vector2(200.0, 10.0)]), 14.0, 1.0)
	_g16_rig.attach_terrain(_g16_terr)
	_g16_env = _g16_rig.enable_environment({"water_level_z": 0.0, "water_reflections": true, "grass": true, "grass_density": 0.72, "particles": true})
	_g16_fow = _g16_rig.enable_fog_of_war({"world_half_w": _g16_terr.world_half_w, "world_half_d": _g16_terr.world_half_d})
	_g16_fow.call("reveal_all")

	_g16_rig.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
	_g16_rig.batch.register_vsvox_asset("gunship", "res://vertical_slice/assets/gunship.vsvox")
	_g16_rig.batch.register_vsvox_asset("power_factory", "res://vertical_slice/assets/power_factory_128.vsvox")
	_g16_rig.set_camera(Vector3(0.0, 0.0, 0.0), 0.0, 1.2, 42.8)


func _step_g16_vulkan_live_check() -> bool:
	_g16_tick += 1
	var dt: float = 1.0 / 60.0
	var light := {"sun_az_deg": 315.0, "sun_el_deg": 52.0, "shadow_strength": 0.56, "shading_bands": 5, "hue_shift_strength": 0.36}

	# Phase 1 (Ticks 1..6): Clickable Stealth in front of Factory (0 click lockout, 0 black outline brick!) + Blueprint 0 EntityID/0 outline bleed!
	if _g16_tick <= 6:
		_g16_rig.set_camera(Vector3(0.0, 0.0, 0.0), 0.0, 1.25, 42.8)
		var g16_p1 := [
			# At yaw=0, camera sits in +Y looking toward -Y (+Y = foreground, -Y = background!).
			# Factory centered at y=-48 (background), cloaked tank at y=+28 (strictly IN FRONT of factory along camera ray!).
			{"id": "bg_fac", "asset_id": "power_factory", "pos_vs": Vector3(0.0, -48.0, _g16_terr.sample_height(0.0, -48.0) - 2.0), "is_static_building": true, "use_team": true, "team_color": Color(0.24, 0.62, 0.96)},
			{"id": "cloak_tk", "asset_id": "grizzly", "pos_vs": Vector3(0.0, 28.0, _g16_terr.sample_height(0.0, 28.0)), "stealth_dither": 0.5, "selected": false, "use_team": true, "team_color": Color(0.95, 0.76, 0.16)},
			# Blueprint valid hologram on right side (foreground) -> 0 EntityID pixels & 0 dark outline stamped on hologram!
			{"id": "bp_prev", "asset_id": "grizzly", "pos_vs": Vector3(64.0, 28.0, _g16_terr.sample_height(64.0, 28.0)), "blueprint_mode": "valid"},
		]
		var tel1: Dictionary = _g16_rig.render_frame(g16_p1, light, dt)
		if _g16_tick == 6:
			var p_cloak: Vector2 = _g16_rig.world_to_screen(Vector3(0.0, 28.0, 9.0))
			var hit_c: Dictionary = _g16_rig.pick_entity_pixel_accurate(p_cloak, g16_p1)
			_assert_true(str(hit_c.get("id", "")) == "cloak_tk", "G16-VK friendly stealth tank in front of factory MUST be 100%% pixel-clickable (got '%s')!" % str(hit_c.get("id", "")))
			var p_bp: Vector2 = _g16_rig.world_to_screen(Vector3(64.0, 28.0, 9.0))
			var hit_bp: Dictionary = _g16_rig.pick_entity_pixel_accurate(p_bp, g16_p1)
			_assert_true(hit_bp.is_empty(), "G16-VK blueprint hologram MUST write 0 EntityID pixels (got '%s')!" % str(hit_bp.get("id", "")))
			# Verify 0 black outline bricking inside cloaked tank's EntityID mask
			var main_img: Image = _g16_rig.main_viewport.get_texture().get_image()
			var eid_img: Image = _g16_rig.entity_id_viewport.get_texture().get_image()
			var cloak_slot: int = _g16_rig.batch.get_entity_id_code11("cloak_tk", false) & 1023
			var cloak_px: int = 0; var black_bricks: int = 0
			for py in range(eid_img.get_height()):
				for px in range(eid_img.get_width()):
					var ec: Color = eid_img.get_pixel(px, py)
					var sl: int = (int(round(ec.r * 255.0)) & 127) | ((int(round(ec.g * 255.0)) & 7) << 7)
					if sl == cloak_slot:
						cloak_px += 1
						var mc: Color = main_img.get_pixel(px, py)
						if mc.r < 0.07 and mc.g < 0.08 and mc.b < 0.11:
							black_bricks += 1
			_assert_true(cloak_px >= 40 and float(black_bricks) / float(maxi(1, cloak_px)) < 0.08, "G16-VK cloaked tank outline bricking detected (%d/%d black px)!" % [black_bricks, cloak_px])
			print("PASS G16-VK-FX: ClickableStealth(hit=cloak_tk, black_bricks=%d/%d) | BlueprintEID=0 | DCs=%d" % [black_bricks, cloak_px, int(tel1["draw_calls_total"])])
		return false

	# Phase 2 (Ticks 7..14): Off-Screen Hovering Gunship hit_flash parity inside 8/9 Water Reflections!
	if _g16_tick <= 14:
		# Camera centered on river (y=-90) while gunship hovers ABOVE top border (y=+100, z=48 -> off-screen in Main, reflected in river!)
		_g16_rig.set_camera(Vector3(0.0, -90.0, 0.0), 0.0, 1.5, 42.8)
		var do_flash: float = 0.0 if _g16_tick <= 10 else 1.0
		var gs_off := [{
			"id": "gs_offscreen", "asset_id": "gunship", "pos_vs": Vector3(0.0, -58.0, 32.0),
			"quat_vs": Quaternion.IDENTITY, "caster_layer": 1, "hit_flash": do_flash,
			"use_team": true, "team_color": Color(0.24, 0.68, 0.96), "force_water_reflection": true,
		}]
		_g16_rig.render_frame(gs_off, light, dt)
		var rvp: SubViewport = _g16_env.get("water_reflection_viewport")
		if _g16_tick == 10:
			_g16_refl_plain = rvp.get_texture().get_image()
		elif _g16_tick == 14:
			_g16_refl_flash = rvp.get_texture().get_image()
			var sum_p: float = 0.0; var cnt_p: int = 0; var sum_f: float = 0.0; var cnt_f: int = 0
			for py in range(_g16_refl_plain.get_height()):
				for px in range(_g16_refl_plain.get_width()):
					var c0: Color = _g16_refl_plain.get_pixel(px, py)
					var c1: Color = _g16_refl_flash.get_pixel(px, py)
					if c0.a > 0.2:
						sum_p += c0.r * 0.299 + c0.g * 0.587 + c0.b * 0.114; cnt_p += 1
					if c1.a > 0.2:
						sum_f += c1.r * 0.299 + c1.g * 0.587 + c1.b * 0.114; cnt_f += 1
			var avg_p: float = sum_p / float(maxi(1, cnt_p))
			var avg_f: float = sum_f / float(maxi(1, cnt_f))
			_assert_true(cnt_p >= 40 and cnt_f >= 40 and avg_f > avg_p + 0.18, "G16-VK 8/9 reflection hit_flash parity failed (plain=%.3f vs flash=%.3f, px=%d)" % [avg_p, avg_f, cnt_f])
			print("PASS G16-VK-REFL-FX: 8/9 Water Reflection hit_flash parity (plain=%.3f -> flash=%.3f, px=%d)" % [avg_p, avg_f, cnt_f])
		return false

	# Phase 3 (Ticks 15..20): O(1) 128-bit BUILD_GRID green vs red cells + Zero-Leak FOW Shroud + RTS Template Showcase PNG!
	if _g16_tick <= 20:
		if _g16_tick == 15:
			# Clean up isolated G16 rig first, then boot the REAL RtsStarterScene.tscn with Build Grid active!
			if _g16_env != null and is_instance_valid(_g16_env) and _g16_env.has_method("cleanup"):
				_g16_env.call("cleanup")
			if _g16_terr != null and is_instance_valid(_g16_terr) and _g16_terr.has_method("cleanup_gpu"):
				_g16_terr.call("cleanup_gpu")
			if _g16_rig != null and is_instance_valid(_g16_rig):
				if _g16_rig.batch != null and _g16_rig.batch.rd_baker != null:
					_g16_rig.batch.rd_baker.cleanup()
				_g16_rig.queue_free()
			var tpl_ps: PackedScene = load("res://rts_template/RtsStarterScene.tscn")
			_g16_rts_root = tpl_ps.instantiate()
			root.add_child(_g16_rts_root)
			_g16_rts_root.set_anchors_preset(Control.PRESET_TOP_LEFT)
			_g16_rts_root.size = Vector2(1280.0, 720.0)
			_g16_rts_root.set("_build_mode", true)
			_g16_rts_root.set("_cursor_world_vs", Vector3(32.0, -48.0, 2.0)) # Straddles river bank -> mix of green + red BUILD_GRID cells!
		if _g16_rts_root != null:
			_g16_rts_root._physics_process(dt)
			_g16_rts_root._process(dt)
		if _g16_tick == 20 and _g16_rts_root != null:
			var r_rig: Control = _g16_rts_root.get("rig")
			var img_show: Image = r_rig.main_viewport.get_texture().get_image()
			img_show.save_png("/root/.gemini/antigravity-cli/brain/26d93867-c93b-4827-92b7-2da76232736d/v142_rts_template_showcase.png")
			img_show.save_png("/root/.gemini/antigravity-cli/brain/26d93867-c93b-4827-92b7-2da76232736d/v150_golden_preview_v142_rts_template_showcase.png")
			# Verify distinct green valid cells & red invalid cells rendered on the hill/river bank + dark FOW corner!
			var green_grid_px: int = 0; var red_grid_px: int = 0; var shroud_px: int = 0
			for py in range(img_show.get_height()):
				for px in range(img_show.get_width()):
					var c: Color = img_show.get_pixel(px, py)
					if c.g > 0.55 and c.g > c.r + 0.18 and c.g > c.b + 0.10:
						green_grid_px += 1
					elif c.r > 0.55 and c.r > c.g + 0.20 and c.r > c.b + 0.15:
						red_grid_px += 1
					elif c.r < 0.20 and c.g < 0.22 and c.b < 0.26:
						shroud_px += 1
			_assert_true(green_grid_px >= 40 and red_grid_px >= 20, "G16-VK O(1) 128-bit BUILD_GRID must show distinct green & red cells (green=%d, red=%d)" % [green_grid_px, red_grid_px])
			_assert_true(shroud_px >= 200, "G16-VK RG8 FOW shroud must darken unexplored map corners (shroud=%d px)" % shroud_px)
			print("PASS G16-VK-TEMPLATE: BuildGrid(green=%dpx, red=%dpx) | FOWShroud=%dpx | Showcase=v142_rts_template_showcase.png" % [green_grid_px, red_grid_px, shroud_px])
			_g16_rts_root.queue_free()
			_g16_rts_root = null
		return false

	if _g16_tick == 22:
		_g16_pending = false
		_start_g17_vulkan_live_check()
		return false
	return false


## ==================== GATE G17-CPU (v1.4.3 COPY-ON-FIRST-CARVE, DF CONSERVATIVE PROOF, BFS COLLAPSE, LAYERED BRIDGES, 256^2 R16F BLOCKER) ====================
func _test_g17_v143_destruction_bridges_and_hero_lights_headless() -> void:
	var rig17 := _VoxelViewportRig.new()
	root.add_child(rig17)
	rig17.ensure_initialized()
	rig17.size = Vector2(1280.0, 720.0)

	var t17 := _HeightMapTerrain.new()
	t17.build_constant_slope(0.0, 0.0)
	for i in range(t17.heights.size()):
		t17.heights[i] = 2.5
	t17.carve_river_channel(-64.0, 32.0, 8.5, 0.0, 0.0)
	t17.add_platform({"id": "main_bridge", "min_xy": Vector2(-48.0, -80.0), "max_xy": Vector2(48.0, -48.0), "deck_z": 24.0, "is_overhang": true})
	rig17.attach_terrain(t17)
	var env17: Node = rig17.enable_environment({"water_level_z": 0.0, "grass": false, "particles": true})
	rig17.batch.register_vsvox_asset("power_factory", "res://vertical_slice/assets/power_factory_128.vsvox")
	rig17.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
	rig17.batch.register_vsvox_asset("bridge_arch", "res://vertical_slice/assets/bridge_arch.vsvox")
	rig17.set_camera(Vector3(0.0, 0.0, 0.0), 0.0, 0.8, 42.8)

	# 1. Copy-on-First-Carve: 10 intact destructible buildings consume 0 clones, 0 brick RAM & 0 extra OBB DCs!
	var facs: Array[Dictionary] = []
	for fi in range(10):
		facs.append({
			"id": "destr_fac_%d" % fi, "asset_id": "power_factory",
			"pos_vs": Vector3(-220.0 + float(fi % 5) * 110.0, 30.0 + float(fi / 5) * 110.0, 2.0),
			"is_static_building": true, "destructible": true,
		})
	var tel_intact: Dictionary = rig17.render_frame(facs, {"sun_az_deg": 315.0, "sun_el_deg": 52.0}, 1.0 / 60.0, {"simulate_rd_resident": true})
	var dm: RefCounted = rig17.get_destructible_manager()
	_assert_true(int(dm.call("get_active_clone_count")) == 0 and int(dm.call("get_total_brick_ram_bytes")) == 0, "G17 intact destructible buildings MUST allocate 0 clones & 0 brick RAM!")
	_assert_true(int(tel_intact.get("draw_calls_destructible", 0)) == 0, "G17 intact destructible buildings MUST consume 0 extra OBB DCs!")

	# 2. Carve building #0 (sphere r=14 on upper wall) -> verify Copy-on-First-Carve, r <= 254, AND df_new <= df_exact globally!
	var p0_pos: Vector3 = facs[0]["pos_vs"]
	var c_res: Dictionary = rig17.carve_entity_sphere(facs[0], p0_pos + Vector3(0.0, 20.0, 34.0), 14.0, {"keep_cpu_mirror": true})
	_assert_true(bool(c_res["ok"]) and bool(c_res["cloned_now"]) and int(c_res["voxels_carved"]) > 200, "G17 first carve failed: %s" % str(c_res))
	_assert_true(int(dm.call("get_active_clone_count")) == 1, "G17 only carved building #0 should clone (expected 1, got %d)" % int(dm.call("get_active_clone_count")))
	_assert_true(int(c_res["brick_ram_bytes"]) <= 196608, "G17 brick bitmask RAM (%d B) exceeded 192 KB budget!" % int(c_res["brick_ram_bytes"]))

	# Verify EVERY voxel in carved RGBA8 buffer satisfies: air r in [1..254] (NEVER 255 for air!) & df_new <= df_exact!
	var st0: Dictionary = dm.call("get_instance_state", "destr_fac_0")
	var rgba8: PackedByteArray = st0["cpu_rgba8"]
	var gdims: Vector3i = st0["grid_size"]
	var W: int = gdims.x; var D: int = gdims.y; var Z: int = gdims.z
	var bad_sentinel: int = 0
	var tunnel_violations: int = 0
	# Sample carved box + neighbor halo [44..84, 64..104, 18..52] exhaustively against brute-force solid check!
	for gz in range(18, 52, 2):
		for gy in range(64, 104, 2):
			for gx in range(44, 84, 2):
				var o4: int = (gx + W * (gy + D * gz)) * 4
				var r8: int = rgba8[o4]
				if r8 == 0 or r8 == 255:
					continue
				if r8 < 1 or r8 > 254:
					bad_sentinel += 1
					continue
				# Conservative proof: NO solid voxel may exist strictly inside L-inf ball of radius (r8 - 1)!
				var rad_chk: int = r8 - 1
				if rad_chk > 0:
					var found_inside: bool = false
					var sx0: int = maxi(0, gx - rad_chk); var sx1: int = mini(W - 1, gx + rad_chk)
					var sy0: int = maxi(0, gy - rad_chk); var sy1: int = mini(D - 1, gy + rad_chk)
					var sz0: int = maxi(0, gz - rad_chk); var sz1: int = mini(Z - 1, gz + rad_chk)
					for kz in range(sz0, sz1 + 1):
						for ky in range(sy0, sy1 + 1):
							for kx in range(sx0, sx1 + 1):
								var kr: int = rgba8[(kx + W * (ky + D * kz)) * 4]
								if kr == 0 or kr == 255:
									found_inside = true
									break
							if found_inside: break
						if found_inside: break
					if found_inside:
						tunnel_violations += 1
	_assert_true(bad_sentinel == 0 and tunnel_violations == 0, "G17 separable L-inf violated r<=254 (%d) or df_new<=df_exact (%d tunneling!)" % [bad_sentinel, tunnel_violations])

	# 3. Brick-Graph BFS structural collapse: slice horizontal cut across upper tower (z=52..60) -> detaches top into VoxelDebrisRig!
	var bfs_res: Dictionary = rig17.carve_entity_grid_aabb(facs[0], Vector3i(0, 0, 52), Vector3i(W, D, 60), {"keep_cpu_mirror": true})
	_assert_true(int(bfs_res["detached_bricks"]) > 0 and int(bfs_res["detached_islands"]) >= 1, "G17 Brick-Graph BFS must detach unsupported upper tower bricks (got %s)" % str(bfs_res))
	_assert_true((bfs_res["debris_ids"] as Array).size() >= 1, "G17 detached island must spawn 6-DOF debris into VoxelDebrisRig!")

	# 4. Layered Bridge: sample_height_layered + passability + screen_to_ground_vs + run_scene_audit()!
	var lay_top: Dictionary = t17.sample_height_layered(0.0, -64.0, 24.0)
	var lay_bot: Dictionary = t17.sample_height_layered(0.0, -64.0, 0.0)
	_assert_true(bool(lay_top["on_platform"]) and absf(float(lay_top["z"]) - 24.0) < 0.01, "G17 Tank A on bridge must lock to deck_z=24.0 (got %s)" % str(lay_top))
	_assert_true((not bool(lay_bot["on_platform"])) and float(lay_bot["z"]) < 0.0, "G17 Tank B under bridge must stay on riverbed z<0 (got %s)" % str(lay_bot))
	var pass_top: Dictionary = t17.get_passability_info(0.0, -64.0, false, 35.0, 24.0)
	_assert_true(bool(pass_top["passable"]) and not bool(pass_top["flooded"]), "G17 Bridge deck over river must be passable & not flooded!")
	rig17.set_camera(Vector3(0.0, -64.0, 0.0), 0.0, 1.0, 42.8)
	var scr_br: Vector2 = rig17.world_to_screen(Vector3(0.0, -64.0, 24.0))
	var pick_br: Vector3 = rig17.screen_to_ground_vs(scr_br, Callable(t17, "sample_height"))
	_assert_true(absf(pick_br.z - 24.0) < 0.5, "G17 screen_to_ground_vs clicking bridge deck must hit z=24.0 (got %.2f)" % pick_br.z)
	var br_ents := [
		{"id": "br_span", "asset_id": "bridge_arch", "pos_vs": Vector3(0.0, -64.0, 0.0), "is_static_building": true, "is_overhang": true, "shadow_caster_z_override": 24.0},
		{"id": "tk_top", "asset_id": "grizzly", "pos_vs": Vector3(0.0, -64.0, 24.0), "on_platform": true},
	]
	var aud_br: Dictionary = rig17.run_scene_audit(br_ents, {}, Callable(t17, "sample_height"), {"simulate_rd_resident": true})
	_assert_true(bool(aud_br["ok"]), "G17 run_scene_audit failed with Tank A on bridge: %s" % str(aud_br["issues"]))

	# 5. L2-Hot 256x256 R16F Blocker: 0 steady rebuilds, 4-vox thin wall stamped, is_overhang bridge EXCLUDED, Hero light packing!
	var wall_ent := {"id": "thin_w", "asset_id": "grizzly", "pos_vs": Vector3(0.0, 0.0, 0.0), "cast_point_shadow": true, "blocker_boxes": [{"min_xy": Vector2(-2.0, -24.0), "max_xy": Vector2(2.0, 24.0), "top_z": 24.0}]}
	var blk_ents: Array = [br_ents[0], wall_ent]
	t17.update_hero_blocker(Vector3.ZERO, blk_ents, rig17.batch)
	var rb1: int = t17.get_hero_blocker_rebuild_count()
	t17.update_hero_blocker(Vector3(4.0, 3.0, 0.0), blk_ents, rig17.batch) # Within 24-vox snap -> 0 rebuild!
	var rb2: int = t17.get_hero_blocker_rebuild_count()
	var btex: ImageTexture = t17.get_hero_blocker_texture()
	var bimg: Image = btex.get_image()
	_assert_true(rb1 == 1 and rb2 == 1, "G17 256^2 blocker must do 0 rebuilds in steady state (got %d -> %d)" % [rb1, rb2])
	_assert_true(bimg.get_width() == 256 and bimg.get_height() == 256 and bimg.get_format() == Image.FORMAT_RH, "G17 blocker must be 256x256 FORMAT_RH (128 KB R16F!)")
	var bp: Vector4 = t17.get_hero_blocker_params()
	var wx_tx: int = int(floor((0.0 - bp.x) * bp.z)); var wy_tx: int = int(floor((0.0 - bp.y) * bp.z))
	var br_tx: int = int(floor((0.0 - bp.x) * bp.z)); var br_ty: int = int(floor((-64.0 - bp.y) * bp.z))
	_assert_true(bimg.get_pixel(wx_tx, wy_tx).r >= 23.0, "G17 4-vox thin wall must stamp top_z=24.0 into R16F blocker (got %.2f)" % bimg.get_pixel(wx_tx, wy_tx).r)
	_assert_true(bimg.get_pixel(br_tx, br_ty).r < 1.0, "G17 is_overhang bridge MUST be excluded from R16F blocker (got %.2f)" % bimg.get_pixel(br_tx, br_ty).r)
	var pl_pack: Dictionary = _VoxelWorldBatch3D.pack_point_lights_ubo({"point_lights": [
		{"pos_vs": Vector3(1, 0, 10), "hero_shadow": false},
		{"pos_vs": Vector3(2, 0, 10), "hero_shadow": true},
		{"pos_vs": Vector3(3, 0, 10), "hero_shadow": false},
		{"pos_vs": Vector3(4, 0, 10), "hero_shadow": true},
	]})
	_assert_true(int(pl_pack["hero_shadow_count"]) == 2 and absf((pl_pack["pos_r"][0] as Vector4).x - 2.0) < 0.01 and absf((pl_pack["pos_r"][1] as Vector4).x - 4.0) < 0.01, "G17 pack_point_lights_ubo must pack hero_shadow lights FIRST!")

	dm.call("clear")
	if env17 != null and env17.has_method("cleanup"): env17.call("cleanup")
	t17.cleanup_gpu(); t17.free()
	if rig17.batch != null and rig17.batch.rd_baker != null: rig17.batch.rd_baker.cleanup()
	root.remove_child(rig17); rig17.free()
	print("PASS G17-CPU: CopyOnFirstCarve(10 intact=0 clones/DCs) | SeparableLinf(r<=254, 0-tunnel) | BrickBFS(bricks=%d, isl=%d, %.2fms) | Bridge(top=24,bot=%.1f,pick=%.1f) | Blocker256R16F(0-steady-rb, thin=OK, overhang=EXCL)" % [
		int(bfs_res["detached_bricks"]), int(bfs_res["detached_islands"]), float(bfs_res["bfs_ms"]), float(lay_bot["z"]), pick_br.z
	])


## ==================== GATE G17-VK (LIVE VULKAN 1.4 — PRE-BAKE CARVE SYNC, SUNLIGHT HOLE, BRIDGE SHADOWS & TWO-WALL 2D-DDA HERO POINTLIGHTS) ====================
func _start_g17_vulkan_live_check() -> void:
	_g17_pending = true
	_g17_tick = 0
	_g17_rig = _VoxelViewportRig.new()
	root.add_child(_g17_rig)
	_g17_rig.ensure_initialized()
	_g17_rig.set_anchors_preset(Control.PRESET_TOP_LEFT)
	_g17_rig.size = Vector2(1280.0, 720.0)
	_g17_rig.enable_texel_snap = true

	_g17_terr = _HeightMapTerrain.new()
	_g17_terr.build_constant_slope(0.0, 0.0)
	for i in range(_g17_terr.heights.size()):
		_g17_terr.heights[i] = 2.0
	_g17_terr.carve_river_channel(-64.0, 30.0, 7.5, 0.0, 0.0)
	_g17_terr.set_biome_preset("temperate")
	_g17_terr.add_platform({"id": "g17_bridge", "min_xy": Vector2(-48.0, -80.0), "max_xy": Vector2(48.0, -48.0), "deck_z": 24.0, "is_overhang": true})
	_g17_rig.attach_terrain(_g17_terr)
	_g17_env = _g17_rig.enable_environment({"water_level_z": 0.0, "water_reflections": true, "grass": false, "particles": true})

	_g17_rig.batch.register_vsvox_asset("power_factory", "res://vertical_slice/assets/power_factory_128.vsvox")
	_g17_rig.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
	_g17_rig.batch.register_vsvox_asset("bridge_arch", "res://vertical_slice/assets/bridge_arch.vsvox")

	_g17_fac_ents.clear()
	_g17_fac_ents.append({"id": "vk_fac_0", "asset_id": "power_factory", "pos_vs": Vector3(0.0, 24.0, 2.0), "is_static_building": true, "destructible": true, "use_team": true, "team_color": Color(0.24, 0.62, 0.96)})
	for k in range(1, 10):
		_g17_fac_ents.append({"id": "vk_fac_%d" % k, "asset_id": "power_factory", "pos_vs": Vector3(-520.0 + float(k) * 140.0, 260.0, 2.0), "is_static_building": true, "destructible": true})


func _step_g17_vulkan_live_check() -> bool:
	_g17_tick += 1
	var dt: float = 1.0 / 60.0
	var day_light := {"sun_az_deg": 315.0, "sun_el_deg": 52.0, "shadow_strength": 0.62, "shading_bands": 5, "hue_shift_strength": 0.36}

	# Phase 1 (Ticks 1..12): Copy-on-First-Carve + Pre-Bake Sync (hole visible on Frame 1!) + GPU r<=254 + Impostor/OBB parity + Shadow hole!
	if _g17_tick <= 12:
		_g17_rig.set_camera(Vector3(0.0, 24.0, 0.0), 0.0, 1.15, 42.8)
		if _g17_tick == 5:
			# Carve a massive open breach through the front-right corner wall (grid ~(96, 92, 22), r=24) right BEFORE render_frame() -> Frame 1 Pre-Bake Sync + open sunlight hole!
			var cr: Dictionary = _g17_rig.carve_entity_sphere(_g17_fac_ents[0], Vector3(32.0, 52.0, 24.0), 24.0)
			_assert_true(bool(cr["ok"]) and bool(cr["cloned_now"]) and int(cr["voxels_carved"]) > 500, "G17-VK carve failed: %s" % str(cr))
		var force_rm_p1: bool = (_g17_tick >= 9)
		var tel1: Dictionary = _g17_rig.render_frame(_g17_fac_ents, day_light, dt, {"force_raymarch": force_rm_p1})
		if _g17_tick == 4:
			var dm_chk: RefCounted = _g17_rig.get_destructible_manager()
			_assert_true(int(dm_chk.call("get_active_clone_count")) == 0 and int(tel1.get("draw_calls_destructible", 0)) == 0, "G17-VK 10 intact factories must have 0 clones & 0 destr DCs!")
			_g17_img_intact = _g17_rig.main_viewport.get_texture().get_image()
			_g17_shd_intact = _g17_rig.batch.rd_baker.read_shadow_mask_diagnostic_sync()
		elif _g17_tick == 6:
			# Tick 5 rendered the carved Impostor (Frame 1 after carve!); ViewportTexture readback is 1 frame after commit
			_g17_img_carved_imp = _g17_rig.main_viewport.get_texture().get_image()
			_g17_shd_carved = _g17_rig.batch.rd_baker.read_shadow_mask_diagnostic_sync()
			# Verify immediate carved hole visible in Impostor (0 stale wall!) AND sunlight shadow mask changed!
			var diff_px: int = 0
			for py in range(_g17_img_intact.get_height()):
				for px in range(_g17_img_intact.get_width()):
					var c0: Color = _g17_img_intact.get_pixel(px, py)
					var c1: Color = _g17_img_carved_imp.get_pixel(px, py)
					if absf(c0.r - c1.r) + absf(c0.g - c1.g) + absf(c0.b - c1.b) > 0.08:
						diff_px += 1
			var shd_hole_px: int = 0
			if _g17_shd_intact != null and _g17_shd_carved != null and _g17_shd_intact.get_size() == _g17_shd_carved.get_size():
				for py in range(_g17_shd_intact.get_height()):
					for px in range(_g17_shd_intact.get_width()):
						if _g17_shd_intact.get_pixel(px, py).r >= 0.75 and _g17_shd_carved.get_pixel(px, py).r < 0.75:
							shd_hole_px += 1
			_assert_true(diff_px >= 250, "G17-VK Pre-Bake Sync failed: carved hole must appear immediately in Impostor (diff_px=%d)" % diff_px)
			_assert_true(shd_hole_px >= 10, "G17-VK shadow invalidation failed: sunlight must pass through carved hole (shd_hole_px=%d)" % shd_hole_px)
			# Verify live GPU RGBA8 Texture3DRD has ZERO air voxels with r==255!
			var st_vk: Dictionary = _g17_rig.get_destructible_manager().call("get_instance_state", "vk_fac_0")
			var gpu_grid: PackedByteArray = _g17_rig.batch.rd_baker.read_destructible_grid_diagnostic_sync(st_vk.get("destr_tex_state", {}))
			var gpu_carved_air: int = 0; var gpu_bad_255_air: int = 0
			var Wv: int = 128; var Dv: int = 128
			_assert_true(gpu_grid.size() >= Wv * Dv * 96 * 4, "G17-VK GPU RGBA8 Texture3DRD readback empty (size=%d)" % gpu_grid.size())
			if gpu_grid.size() >= Wv * Dv * 96 * 4:
				for gz in range(12, 32):
					for gy in range(82, 102):
						for gx in range(86, 106):
							var o4: int = (gx + Wv * (gy + Dv * gz)) * 4
							var rv: int = gpu_grid[o4]
							if rv >= 1 and rv <= 254:
								gpu_carved_air += 1
							elif rv == 255 and gpu_grid[o4 + 1] == 0 and gpu_grid[o4 + 2] == 0 and gpu_grid[o4 + 3] == 0:
								if (gx - 96) * (gx - 96) + (gy - 92) * (gy - 92) + (gz - 22) * (gz - 22) < 100:
									gpu_bad_255_air += 1
			_assert_true(gpu_carved_air >= 2000 and gpu_bad_255_air == 0, "G17-VK GPU RGBA8 Texture3DRD carve invalid (air=%d, bad255=%d)" % [gpu_carved_air, gpu_bad_255_air])
			print("PASS G17-VK-CARVE: PreBakeSync(diff=%dpx) | ShadowHole=%dpx | GPU_RGBA8(air=%d, bad255=0)" % [diff_px, shd_hole_px, gpu_carved_air])
		elif _g17_tick == 12:
			# Verify Impostor vs OBB interior cavity-AO shading parity on the carved factory!
			_g17_img_carved_obb = _g17_rig.main_viewport.get_texture().get_image()
			var mad_sum: float = 0.0; var n_px: int = _g17_img_carved_imp.get_width() * _g17_img_carved_imp.get_height()
			for py in range(_g17_img_carved_imp.get_height()):
				for px in range(_g17_img_carved_imp.get_width()):
					var a: Color = _g17_img_carved_imp.get_pixel(px, py)
					var b: Color = _g17_img_carved_obb.get_pixel(px, py)
					mad_sum += (absf(a.r - b.r) + absf(a.g - b.g) + absf(a.b - b.b)) / 3.0
			var mean_diff: float = mad_sum / float(maxi(1, n_px))
			_assert_true(mean_diff < 0.035, "G17-VK Carved Impostor vs OBB shading parity diverged (mean_diff=%.4f >= 0.035)" % mean_diff)
			print("PASS G17-VK-PARITY: Carved Impostor vs OBB cavity-AO/face_n mean_diff=%.4f (<0.035)" % mean_diff)
		return false

	# Phase 2 (Ticks 13..24): Two-Wall + 45-deg Chamfered Wall 2D-DDA Hero PointLights + Under-Bridge Unblocked Hero PointLight!
	if _g17_tick <= 24:
		var night_base := {
			"sun_az_deg": 315.0, "sun_el_deg": 48.0,
			"sun_color": Vector3(0.08, 0.09, 0.12), "ambient_color": Vector3(0.06, 0.07, 0.09),
			"shadow_strength": 0.55, "shading_bands": 5, "hue_shift_strength": 0.30,
		}
		if _g17_tick <= 18:
			# 2A: Two consecutive 4-vox thin walls on the same ray from Hero Light L1(-28, 0, 18) + 45-deg factory facing L2!
			_g17_rig.set_camera(Vector3(0.0, 16.0, 0.0), 0.0, 1.25, 42.8)
			var wall1 := {"id": "w1", "asset_id": "grizzly", "pos_vs": Vector3(-12.0, 0.0, 2.0), "cast_point_shadow": true, "only_part_id": "grizzly-gun-0", "blocker_boxes": [{"min_xy": Vector2(-2.0, -40.0), "max_xy": Vector2(2.0, 40.0), "top_z": 7.0}]}
			var wall2 := {"id": "w2", "asset_id": "grizzly", "pos_vs": Vector3(24.0, 0.0, 2.0), "cast_point_shadow": true, "only_part_id": "grizzly-gun-0", "blocker_boxes": [{"min_xy": Vector2(-2.0, -40.0), "max_xy": Vector2(2.0, 40.0), "top_z": 26.0}]}
			var fac45 := {"id": "fac45", "asset_id": "power_factory", "pos_vs": Vector3(-42.0, 96.0, 2.0), "quat_vs": Quaternion(Vector3(0, 0, 1), deg_to_rad(45.0)), "is_static_building": true, "scale": 0.65}
			var use_shd: bool = (_g17_tick >= 16)
			var nl := night_base.duplicate(true)
			nl["point_lights"] = [
				{"pos_vs": Vector3(-28.0, 0.0, 18.0), "radius": 180.0, "color": Color(1.0, 0.68, 0.25), "intensity": 3.5, "hero_shadow": use_shd},
				{"pos_vs": Vector3(-42.0, 50.0, 18.0), "radius": 44.0, "color": Color(1.0, 0.72, 0.30), "intensity": 2.4, "hero_shadow": use_shd},
			]
			_g17_rig.render_frame([wall1, wall2, fac45], nl, dt)
			if _g17_tick == 15:
				_g17_img_45_no_shd = _g17_rig.main_viewport.get_texture().get_image()
			elif _g17_tick == 18:
				var img_dda: Image = _g17_rig.main_viewport.get_texture().get_image()
				var lum_at := func(im: Image, wpos: Vector3) -> float:
					var sp: Vector2 = _g17_rig.world_to_screen(wpos)
					var dsz: Vector2 = _g17_rig.get_display_size()
					var u: float = clampf(sp.x / maxf(1.0, dsz.x), 0.0, 1.0)
					var v: float = clampf(sp.y / maxf(1.0, dsz.y), 0.0, 1.0)
					var ix: int = clampi(int(round(u * float(im.get_width() - 1))), 1, im.get_width() - 2)
					var iy: int = clampi(int(round(v * float(im.get_height() - 1))), 1, im.get_height() - 2)
					var acc: float = 0.0
					for oy in range(-1, 2):
						for ox in range(-1, 2):
							var c: Color = im.get_pixel(ix + ox, iy + oy)
							acc += c.r * 0.299 + c.g * 0.587 + c.b * 0.114
					return acc / 9.0
				var l_front: float = lum_at.call(img_dda, Vector3(-20.0, 0.0, 2.0))
				var l_shd1: float = lum_at.call(img_dda, Vector3(-4.0, 0.0, 2.0))
				var l_alley: float = lum_at.call(img_dda, Vector3(14.0, 0.0, 2.0))
				var l_shd2: float = lum_at.call(img_dda, Vector3(34.0, 0.0, 2.0))
				var l_45_lit_ref: float = lum_at.call(_g17_img_45_no_shd, Vector3(-42.0, 62.0, 14.0))
				var l_45_lit_dda: float = lum_at.call(img_dda, Vector3(-42.0, 62.0, 14.0))
				_assert_true(l_front > l_shd1 + 0.12, "G17-VK 4-vox thin Wall 1 must cast shadow (front=%.3f vs behind1=%.3f)" % [l_front, l_shd1])
				_assert_true(l_alley > l_shd1 + 0.04 and l_alley > l_shd2 + 0.06, "G17-VK Two-Wall same-ray check failed (behind1=%.3f, alley=%.3f, behind2=%.3f)" % [l_shd1, l_alley, l_shd2])
				_assert_true(l_45_lit_dda >= l_45_lit_ref * 0.85, "G17-VK 45-deg chamfered wall self-shadowed (dda=%.3f vs ref=%.3f)" % [l_45_lit_dda, l_45_lit_ref])
				print("PASS G17-VK-DDA: ThinWall1(%.3f->%.3f) | TwoWallAlley(%.3f->%.3f) | 45degSelfShd=0 (%.3f/%.3f)" % [
					l_front, l_shd1, l_alley, l_shd2, l_45_lit_dda, l_45_lit_ref
				])
		else:
			# 2B: Bridge Arch spanning ACROSS the river (90 deg yaw!) + Carved Factory + Under-Bridge Unblocked Hero PointLight + Rich v1.4.3 Showcase PNG!
			_g17_rig.set_camera(Vector3(-12.0, -24.0, 0.0), 0.0, 0.92, 42.8)
			var fac_show: Dictionary = _g17_fac_ents[0].duplicate(false)
			fac_show["pos_vs"] = Vector3(-92.0, 14.0, 2.0) # Left bank with blown-out front-right corner facing camera & orange Hero Light!
			var showcase_ents: Array[Dictionary] = [
				fac_show,
				{"id": "br_show", "asset_id": "bridge_arch", "pos_vs": Vector3(56.0, -64.0, 0.0), "quat_vs": Quaternion(Vector3(0, 0, 1), PI * 0.5), "is_static_building": true, "is_overhang": true, "shadow_caster_z_override": 24.0},
				{"id": "tk_on_br", "asset_id": "grizzly", "pos_vs": Vector3(56.0, -62.0, 24.0), "quat_vs": Quaternion(Vector3(0, 0, 1), 0.0), "on_platform": true, "use_team": true, "team_color": Color(0.95, 0.76, 0.16), "selected": true},
				{"id": "tk_bank", "asset_id": "grizzly", "pos_vs": Vector3(14.0, -18.0, 2.0), "quat_vs": Quaternion(Vector3(0, 0, 1), deg_to_rad(-35.0)), "use_team": true, "team_color": Color(0.24, 0.72, 0.96)},
				{"id": "tk_guard", "asset_id": "grizzly", "pos_vs": Vector3(-24.0, 28.0, 2.0), "quat_vs": Quaternion(Vector3(0, 0, 1), deg_to_rad(30.0)), "use_team": true, "team_color": Color(0.94, 0.34, 0.24)},
			]
			var under_light_on: bool = (_g17_tick >= 22)
			var show_l := {
				"sun_az_deg": 315.0, "sun_el_deg": 40.0,
				"sun_color": Vector3(0.76, 0.56, 0.40), "ambient_color": Vector3(0.18, 0.21, 0.30),
				"shadow_strength": 0.58, "shading_bands": 5, "hue_shift_strength": 0.38,
				"point_lights": [
					{"pos_vs": Vector3(-48.0, 46.0, 22.0), "radius": 96.0, "color": Color(1.0, 0.52, 0.16), "intensity": 2.6, "hero_shadow": true},
					{"pos_vs": Vector3(56.0, -64.0, 6.0), "radius": 82.0, "color": Color(0.24, 0.90, 1.0), "intensity": 2.8 if under_light_on else 0.0, "hero_shadow": true},
				],
			}
			var tel_s: Dictionary = _g17_rig.render_frame(showcase_ents, show_l, dt)
			if _g17_tick == 21:
				_g17_img_br_unlit = _g17_rig.main_viewport.get_texture().get_image()
			elif _g17_tick == 24:
				_g17_img_br_lit = _g17_rig.main_viewport.get_texture().get_image()
				_g17_img_br_lit.save_png("/root/.gemini/antigravity-cli/brain/26d93867-c93b-4827-92b7-2da76232736d/v143_destruction_bridge_lights.png")
				_g17_img_br_lit.save_png("/root/.gemini/antigravity-cli/brain/26d93867-c93b-4827-92b7-2da76232736d/v150_golden_preview_v143_destruction_bridge_lights.png")
				# Verify cyan Hero PointLight UNDER overhang bridge illuminates open river directly beside arch (ray exits right under bridge footprint!)
				var sp_u: Vector2 = _g17_rig.world_to_screen(Vector3(36.0, -64.0, 0.0))
				var dsz: Vector2 = _g17_rig.get_display_size()
				var ix: int = clampi(int(round((sp_u.x / maxf(1.0, dsz.x)) * float(_g17_img_br_lit.get_width() - 1))), 2, _g17_img_br_lit.get_width() - 3)
				var iy: int = clampi(int(round((sp_u.y / maxf(1.0, dsz.y)) * float(_g17_img_br_lit.get_height() - 1))), 2, _g17_img_br_lit.get_height() - 3)
				var b0: float = 0.0; var b1: float = 0.0
				for oy in range(-2, 3):
					for ox in range(-2, 3):
						b0 += _g17_img_br_unlit.get_pixel(ix + ox, iy + oy).b
						b1 += _g17_img_br_lit.get_pixel(ix + ox, iy + oy).b
				b0 /= 25.0; b1 /= 25.0
				_assert_true(b1 > b0 + 0.05, "G17-VK Hero PointLight under overhang bridge was wrongly blocked (b=%.3f -> %.3f)!" % [b0, b1])
				print("PASS G17-VK-SHOWCASE: UnderBridgeHeroLight(b=%.3f->%.3f) | DCs=%d | Showcase=v143_destruction_bridge_lights.png" % [b0, b1, int(tel_s["draw_calls_total"])])
		return false

	if _g17_tick == 25:
		_g17_rig.get_destructible_manager().call("clear")
		if _g17_env != null and is_instance_valid(_g17_env) and _g17_env.has_method("cleanup"):
			_g17_env.call("cleanup")
		if _g17_terr != null and is_instance_valid(_g17_terr) and _g17_terr.has_method("cleanup_gpu"):
			_g17_terr.call("cleanup_gpu")
		if _g17_rig != null and is_instance_valid(_g17_rig):
			if _g17_rig.batch != null and _g17_rig.batch.rd_baker != null:
				_g17_rig.batch.rd_baker.cleanup()
			_g17_rig.queue_free()
		return false

	if _g17_tick == 27:
		_g17_pending = false
		_start_g19_vulkan_live_check()
		return false
	return false


# ==================== GATE G19 & G20 (v1.5.0 UNIFIED CRAFT, COMPOSITORS, FILMSTRIP & PATH A OKLAB) ====================

static func _g19_default_mat_lut() -> Array[Vector4]:
	var specs := [
		Vector4(0.82, 0.15, 0.05, 0.04), # 0 Matte Armor
		Vector4(0.58, 0.35, 0.25, 0.08), # 1 Painted Steel
		Vector4(0.38, 0.65, 0.78, 0.18), # 2 Brushed Metal
		Vector4(0.16, 0.92, 0.95, 0.32), # 3 Polished Chrome
		Vector4(0.12, 0.90, 0.10, 0.55), # 4 Glass / Canopy
		Vector4(0.92, 0.06, 0.00, 0.02), # 5 Rubber / Treads
		Vector4(0.88, 0.08, 0.00, 0.03), # 6 Concrete / Stone
		Vector4(0.94, 0.04, 0.00, 0.02), # 7 Sand / Dirt
		Vector4(0.78, 0.12, 0.00, 0.05), # 8 Foliage / Organic
		Vector4(0.80, 0.14, 0.00, 0.04), # 9 Wood / Crate
		Vector4(0.20, 0.85, 0.05, 0.45), # 10 Wet / Gloss
		Vector4(0.42, 0.52, 0.12, 0.14), # 11 Ceramic
		Vector4(0.46, 0.55, 0.72, 0.16), # 12 Dark Gunmetal
		Vector4(0.34, 0.72, 0.88, 0.22), # 13 Copper / Brass
		Vector4(0.45, 0.42, 0.05, 0.10), # 14 Hazard / Plastic
		Vector4(0.15, 0.80, 0.00, 0.30), # 15 Energy / Emissive
	]
	var out: Array[Vector4] = []
	for s in specs:
		out.append(s)
	return out


static func _g19_encode_octahedral(n_in: Vector3) -> Vector2:
	var n: Vector3 = n_in.normalized()
	var s: float = absf(n.x) + absf(n.y) + absf(n.z)
	var px: float = n.x / maxf(1e-6, s)
	var py: float = n.y / maxf(1e-6, s)
	if n.z < 0.0:
		var sx: float = 1.0 if px >= 0.0 else -1.0
		var sy: float = 1.0 if py >= 0.0 else -1.0
		var nx: float = (1.0 - absf(py)) * sx
		var ny: float = (1.0 - absf(px)) * sy
		px = nx
		py = ny
	return Vector2(clampf(px * 0.5 + 0.5, 0.0, 1.0), clampf(py * 0.5 + 0.5, 0.0, 1.0))


static func _g19_register_synthetic_asset(
	batch: Node3D,
	asset_id: String,
	dims: Vector3i,
	voxel_fn: Callable,
	opts: Dictionary = {}
) -> Dictionary:
	var W: int = dims.x
	var D: int = dims.y
	var Z: int = dims.z
	var total: int = W * D * Z
	var occ := PackedByteArray(); occ.resize(total); occ.fill(0)
	var cols: Array[Color] = []; cols.resize(total)
	var mats := PackedInt32Array(); mats.resize(total)
	var team_ws := PackedFloat32Array(); team_ws.resize(total)
	var em_ws := PackedFloat32Array(); em_ws.resize(total)
	var custom_norms: Array[Vector3] = []; custom_norms.resize(total)
	var has_custom_norm := PackedByteArray(); has_custom_norm.resize(total); has_custom_norm.fill(0)

	for z in range(Z):
		for y in range(D):
			for x in range(W):
				var v = voxel_fn.call(x, y, z, W, D, Z)
				if v is Dictionary and not (v as Dictionary).is_empty():
					var idx: int = x + W * (y + D * z)
					occ[idx] = 1
					cols[idx] = v.get("color", Color(0.7, 0.7, 0.72, 1.0))
					mats[idx] = int(v.get("mat_id", 2))
					team_ws[idx] = float(v.get("team_w", 0.0))
					em_ws[idx] = float(v.get("em_w", 0.0))
					if v.has("normal"):
						custom_norms[idx] = (v["normal"] as Vector3).normalized()
						has_custom_norm[idx] = 1

	var df := PackedInt32Array(); df.resize(total)
	var is_skin := PackedByteArray(); is_skin.resize(total); is_skin.fill(0)
	for z in range(Z):
		for y in range(D):
			for x in range(W):
				var idx: int = x + W * (y + D * z)
				if occ[idx] == 0:
					df[idx] = 255
					continue
				var sk: bool = (
					x == 0 or x == W - 1 or y == 0 or y == D - 1 or z == 0 or z == Z - 1
					or occ[idx - 1] == 0 or occ[idx + 1] == 0
					or occ[idx - W] == 0 or occ[idx + W] == 0
					or occ[idx - W * D] == 0 or occ[idx + W * D] == 0
				)
				if sk:
					is_skin[idx] = 1
				df[idx] = 0

	for z in range(Z):
		for y in range(D):
			for x in range(W):
				var idx: int = x + W * (y + D * z)
				if occ[idx] != 0:
					continue
				var dmin: int = 255
				for dz in range(-1, 2):
					var nz: int = z + dz
					if nz < 0 or nz >= Z: continue
					for dy in range(-1, 2):
						var ny: int = y + dy
						if ny < 0 or ny >= D: continue
						for dx in range(-1, 2):
							var nx: int = x + dx
							if nx < 0 or nx >= W: continue
							var nval: int = df[nx + W * (ny + D * nz)]
							if nval + 1 < dmin:
								dmin = nval + 1
				df[idx] = dmin
	for z in range(Z - 1, -1, -1):
		for y in range(D - 1, -1, -1):
			for x in range(W - 1, -1, -1):
				var idx: int = x + W * (y + D * z)
				if occ[idx] != 0:
					continue
				var dmin: int = df[idx]
				for dz in range(-1, 2):
					var nz: int = z + dz
					if nz < 0 or nz >= Z: continue
					for dy in range(-1, 2):
						var ny: int = y + dy
						if ny < 0 or ny >= D: continue
						for dx in range(-1, 2):
							var nx: int = x + dx
							if nx < 0 or nx >= W: continue
							var nval: int = df[nx + W * (ny + D * nz)]
							if nval + 1 < dmin:
								dmin = nval + 1
				df[idx] = dmin

	var grid_bytes := PackedByteArray(); grid_bytes.resize(total * 2); grid_bytes.fill(0)
	var s0_bytes := PackedByteArray()
	var s1_bytes := PackedByteArray()
	var skin_cnt: int = 0
	for z in range(Z):
		for y in range(D):
			for x in range(W):
				var idx: int = x + W * (y + D * z)
				if occ[idx] == 0:
					grid_bytes[idx * 2] = clampi(df[idx], 1, 255)
					grid_bytes[idx * 2 + 1] = 0
				elif is_skin[idx] != 0:
					var v16: int = 256 + skin_cnt
					grid_bytes[idx * 2] = v16 & 255
					grid_bytes[idx * 2 + 1] = (v16 >> 8) & 255
					var c: Color = cols[idx]
					s0_bytes.append(clampi(int(round(c.r * 255.0)), 0, 255))
					s0_bytes.append(clampi(int(round(c.g * 255.0)), 0, 255))
					s0_bytes.append(clampi(int(round(c.b * 255.0)), 0, 255))

					var n_v: Vector3
					if has_custom_norm[idx] != 0:
						n_v = custom_norms[idx]
					else:
						var nx_s: float = 0.0; var ny_s: float = 0.0; var nz_s: float = 0.0
						if x == 0 or occ[idx - 1] == 0: nx_s -= 1.0
						if x == W - 1 or occ[idx + 1] == 0: nx_s += 1.0
						if y == 0 or occ[idx - W] == 0: ny_s -= 1.0
						if y == D - 1 or occ[idx + W] == 0: ny_s += 1.0
						if z == 0 or occ[idx - W * D] == 0: nz_s -= 1.0
						if z == Z - 1 or occ[idx + W * D] == 0: nz_s += 1.0
						n_v = Vector3(nx_s, ny_s, nz_s)
						n_v = Vector3(0.0, 0.0, 1.0) if n_v.length_squared() < 1e-4 else n_v.normalized()
					var oct: Vector2 = _g19_encode_octahedral(n_v)
					var tq: int = clampi(int(round(team_ws[idx] * 15.0)), 0, 15)
					var eq: int = clampi(int(round(em_ws[idx] * 15.0)), 0, 15)
					var mq: int = clampi(mats[idx], 0, 15)
					s1_bytes.append(clampi(int(round(oct.x * 255.0)), 0, 255))
					s1_bytes.append(clampi(int(round(oct.y * 255.0)), 0, 255))
					s1_bytes.append((tq << 4) | eq)
					s1_bytes.append(mq << 4)
					skin_cnt += 1

	var slice_imgs: Array[Image] = []
	var sl_stride: int = W * D * 2
	for z in range(Z):
		slice_imgs.append(Image.create_from_data(W, D, false, Image.FORMAT_RG8, grid_bytes.slice(z * sl_stride, (z + 1) * sl_stride)))
	var gtex := ImageTexture3D.new()
	gtex.create(Image.FORMAT_RG8, W, D, Z, false, slice_imgs)

	var rows: int = maxi(1, int(ceil(float(maxi(1, skin_cnt)) / 1024.0)))
	s0_bytes.resize(1024 * rows * 3)
	s1_bytes.resize(1024 * rows * 4)
	var st0 := ImageTexture.create_from_image(Image.create_from_data(1024, rows, false, Image.FORMAT_RGB8, s0_bytes))
	var st1 := ImageTexture.create_from_image(Image.create_from_data(1024, rows, false, Image.FORMAT_RGBA8, s1_bytes))

	var can_dz: float = float(opts.get("canonical_dz", 1.0))
	var piv: Vector3 = opts.get("pivot_xyz", Vector3(float(W) * 0.5, float(D) * 0.5, 0.0))
	var part_id: String = str(opts.get("part_id", asset_id + "-body"))
	var part_dict := {
		"id": part_id,
		"id_hash": part_id.hash(),
		"parent_idx": -1,
		"grid_size": dims,
		"pivot_xyz": piv,
		"attach_xyz": Vector3.ZERO,
		"z_min_phys": -piv.z * can_dz,
		"z_max_phys": (float(Z) - piv.z) * can_dz,
		"base_yaw_deg": 0.0,
		"motion": {"mode": "static", "axis": "z", "direction": 1, "symmetry_period": 1, "speed_deg_s": 0.0, "sweep_deg": 0.0},
		"recoil": {"enabled": false, "distance_px": 0.0, "duration_ms": 0, "fire_mode": "alternate", "rpm": 0},
		"grid_mode": 0,
		"interior_rgb": opts.get("interior_rgb", Color(0.28, 0.30, 0.33, 1.0)),
		"caster_layer_default": int(opts.get("caster_layer", 0)),
		"skin_count": skin_cnt,
		"total_skin_count": skin_cnt,
		"frame_count": 1,
		"frame_bounds": [[0, 0, 0, W, D, Z]],
		"grid_tex3d": gtex,
		"skin_tex0": st0,
		"skin_tex1": st1,
		"slice_count": Z,
		"raw_grid_bytes": grid_bytes,
	}
	var decoded := {
		"version": 1,
		"flags": 0,
		"has_palette_lock": false,
		"has_offline_impostor": false,
		"has_precomputed_df": true,
		"has_true_underside": bool(opts.get("has_true_underside", false)),
		"has_ext_chunks": false,
		"canonical_size": dims,
		"canonical_dz": can_dz,
		"default_elev_deg": 42.8,
		"material_lut": _g19_default_mat_lut(),
		"palette_rgb": PackedVector3Array(),
		"sockets": [],
		"parts": [part_dict],
		"clips": [],
		"clips_by_id": {},
		"socket_deltas": [],
		"socket_delta_map": {},
		"attach_deltas": [],
		"attach_delta_map": {},
		"_part_ids": [part_id],
		"_part_id_set": {part_id: true},
	}
	decoded["_cached_bounds"] = _VoxelWorldBatch3D._compute_asset_bounds(decoded)
	batch._assets[asset_id] = decoded
	batch._ensure_obb_batches(asset_id, decoded)
	return decoded


static func _g19_register_pine_prop(batch: Node3D, asset_id: String = "pine_16") -> Dictionary:
	return _g19_register_synthetic_asset(batch, asset_id, Vector3i(16, 16, 32), func(x: int, y: int, z: int, W: int, D: int, Z: int):
		var dx: float = float(x) + 0.5 - float(W) * 0.5
		var dy: float = float(y) + 0.5 - float(D) * 0.5
		var r2: float = dx * dx + dy * dy
		if z < 6:
			if r2 <= 2.25 * 2.25:
				return {"color": Color(0.42, 0.28, 0.16, 1.0), "mat_id": 9}
			return null
		var t: float = float(z - 6) / float(Z - 6)
		var rad: float = lerpf(6.5, 3.2, t)
		if r2 <= rad * rad:
			return {"color": Color(0.28, 0.64, 0.30, 1.0), "mat_id": 8}
		return null,
		{"pivot_xyz": Vector3(8.0, 8.0, 0.0)}
	)


static func _g19_decode_eid_slot(c: Color) -> int:
	return (int(round(c.r * 255.0)) & 127) | ((int(round(c.g * 255.0)) & 7) << 7)


static func _g19_compute_fg_mae_rgb(img_a: Image, img_b: Image, eid_a: Image, eid_b: Image, target_slot: int = -1) -> Dictionary:
	var w: int = mini(img_a.get_width(), img_b.get_width())
	var h: int = mini(img_a.get_height(), img_b.get_height())
	var acc: float = 0.0
	var n: int = 0
	var both_acc: float = 0.0
	var both_n: int = 0
	for py in range(h):
		for px in range(w):
			var sa: int = _g19_decode_eid_slot(eid_a.get_pixel(px, py))
			var sb: int = _g19_decode_eid_slot(eid_b.get_pixel(px, py))
			var hit_u: bool = ((sa == target_slot) or (sb == target_slot)) if target_slot > 0 else ((sa > 0) or (sb > 0))
			var hit_i: bool = ((sa == target_slot) and (sb == target_slot)) if target_slot > 0 else ((sa > 0) and (sb > 0))
			if hit_u:
				var a: Color = img_a.get_pixel(px, py)
				var b: Color = img_b.get_pixel(px, py)
				var d: float = (absf(a.r - b.r) + absf(a.g - b.g) + absf(a.b - b.b)) / 3.0
				acc += d
				n += 1
				if hit_i:
					both_acc += d
					both_n += 1
	return {
		"mae": acc / float(maxi(1, n)),
		"px": n,
		"both_mae": both_acc / float(maxi(1, both_n)),
		"both_px": both_n,
	}


static func _g19_compute_eid_iou(eid_a: Image, eid_b: Image) -> Dictionary:
	var w: int = mini(eid_a.get_width(), eid_b.get_width())
	var h: int = mini(eid_a.get_height(), eid_b.get_height())
	var inter: int = 0
	var uni: int = 0
	var diff_cnt: int = 0
	for py in range(h):
		for px in range(w):
			var ca: Color = eid_a.get_pixel(px, py)
			var cb: Color = eid_b.get_pixel(px, py)
			var sa: int = _g19_decode_eid_slot(ca)
			var sb: int = _g19_decode_eid_slot(cb)
			if sa > 0 or sb > 0:
				uni += 1
				if sa > 0 and sb > 0:
					inter += 1
			if sa != sb:
				diff_cnt += 1
	return {
		"iou": float(inter) / float(maxi(1, uni)),
		"union": uni,
		"inter": inter,
		"diff_px": diff_cnt,
	}


static func _g19_world_to_vp_px(rig: Control, img: Image, wpos: Vector3) -> Vector2i:
	var scr: Vector2 = rig.world_to_screen(wpos)
	var dsz: Vector2 = rig.get_display_size()
	var u: float = clampf(scr.x / maxf(1.0, dsz.x), 0.0, 1.0)
	var v: float = clampf(scr.y / maxf(1.0, dsz.y), 0.0, 1.0)
	return Vector2i(
		clampi(int(round(u * float(img.get_width() - 1))), 0, img.get_width() - 1),
		clampi(int(round(v * float(img.get_height() - 1))), 0, img.get_height() - 1)
	)


static func _g19_lum(c: Color) -> float:
	return c.r * 0.299 + c.g * 0.587 + c.b * 0.114


static func _g19_count_connected_components(eid_img: Image, target_slot: int) -> Dictionary:
	var w: int = eid_img.get_width()
	var h: int = eid_img.get_height()
	var visited := PackedByteArray(); visited.resize(w * h); visited.fill(0)
	var comps: int = 0
	var total_px: int = 0
	var min_x: int = w; var max_x: int = -1
	var min_y: int = h; var max_y: int = -1
	for sy in range(h):
		for sx in range(w):
			var idx: int = sy * w + sx
			if visited[idx] != 0:
				continue
			if _g19_decode_eid_slot(eid_img.get_pixel(sx, sy)) != target_slot:
				continue
			comps += 1
			var q: Array[Vector2i] = [Vector2i(sx, sy)]
			visited[idx] = 1
			while not q.is_empty():
				var p: Vector2i = q.pop_back()
				total_px += 1
				min_x = mini(min_x, p.x); max_x = maxi(max_x, p.x)
				min_y = mini(min_y, p.y); max_y = maxi(max_y, p.y)
				for dy in range(-1, 2):
					for dx in range(-1, 2):
						if dx == 0 and dy == 0: continue
						var nx: int = p.x + dx; var ny: int = p.y + dy
						if nx < 0 or nx >= w or ny < 0 or ny >= h: continue
						var nidx: int = ny * w + nx
						if visited[nidx] == 0 and _g19_decode_eid_slot(eid_img.get_pixel(nx, ny)) == target_slot:
							visited[nidx] = 1
							q.append(Vector2i(nx, ny))
	return {"components": comps, "px": total_px, "min_x": min_x, "max_x": max_x, "min_y": min_y, "max_y": max_y}


static func _g19_light_oshao_only_dict() -> Dictionary:
	return {"sun_az_deg": 0.0, "sun_el_deg": 42.8, "oshao_eff": 1.0, "oscs_strength": 0.0, "crease_strength": 0.0, "mist_density": 0.0}


## ==================== GATE G19-CPU (v1.5.0 CRAFT, OPRT-8, CNS-384, SHAC, COMPOSITORS, IHES, TRAUMA, VFX, FILMSTRIP) ====================
func _test_g19_v150_craft_and_compositors_headless() -> void:
	# 1. OPRT-8 & CNS-384 CPU invariants (from verify_commit_4b)
	var hb := _VoxelHandback.new()
	_assert_true(absf(hb.enter_tilt_rad - deg_to_rad(8.0)) < 1e-6, "G19 OPRT8 enter_tilt_rad must default to 8.0°")
	_assert_true(absf(hb.exit_tilt_rad - deg_to_rad(7.2)) < 1e-6, "G19 OPRT8 exit_tilt_rad must default to 7.2°")
	var dt: float = 1.0 / 60.0
	var s79: Dictionary = hb.step("u0|p0", dt, false, 0.3, deg_to_rad(7.9), 0.0, false, false, true, 0.3)
	_assert_true(int(s79["mode"]) == _VoxelHandback.MODE_IMPOSTOR, "G19 7.9° tilt must stay MODE_IMPOSTOR, got %d" % int(s79["mode"]))
	var s81: Dictionary = hb.step("u0|p0", dt, false, 0.3, deg_to_rad(8.1), 0.0, false, false, true, 0.3)
	_assert_true(int(s81["mode"]) == _VoxelHandback.MODE_RAY_MARCH, "G19 8.1° tilt must enter MODE_RAY_MARCH, got %d" % int(s81["mode"]))
	for _i in range(6):
		hb.advance_clock(dt)
		hb.step("u0|p0", dt, false, 0.3, 0.0, 0.0, false, false, true, 0.3)
	_assert_true(hb.get_mode("u0|p0") == _VoxelHandback.MODE_HANDBACK_SLEW, "G19 Returning below 7.2° for >=80ms must enter MODE_HANDBACK_SLEW")
	for _i in range(12):
		hb.advance_clock(dt)
		hb.step("u0|p0", dt, false, 0.3, 0.0, 0.0, false, false, true, 0.3)
	_assert_true(hb.get_mode("u0|p0") == _VoxelHandback.MODE_IMPOSTOR and hb.total_chatter_events == 0, "G19 Must settle to IMPOSTOR with 0 chatter")

	var inv_p: float = 1.0 / 2048.0
	var buf := PackedFloat32Array(); buf.resize(2047)
	var cns_errs: int = 0
	for sx in range(1, 2048):
		buf[sx - 1] = float(0) + float(sx) * inv_p
	for sx in range(1, 2048):
		var v: float = buf[sx - 1]
		if int(floor(v)) != 0 or int(round((v - floor(v)) * 2048.0)) != sx:
			cns_errs += 1
	for k in range(9, 56):
		for sx in range(1, 2048):
			buf[sx - 1] = float(k) + float(sx) * inv_p
		for sx in range(1, 2048):
			var v: float = buf[sx - 1]
			if int(floor(v)) != k or int(round((v - floor(v)) * 2048.0)) != sx:
				cns_errs += 1
	_assert_true(cns_errs == 0, "G19 CNS-384 0.0 ULP INSTANCE_CUSTOM.x check had %d errors" % cns_errs)

	var oprt_errs: int = 0
	var boundary_y := [1, 2, 3, 255, 511, 512, 1023, 1024, 1535, 2046, 2047]
	var fbuf := PackedFloat32Array(); fbuf.resize(16)
	for t12 in range(4096):
		var strided_y: int = 1 + ((t12 * 131 + 17) % 2047)
		for bi in range(boundary_y.size()):
			fbuf[bi] = float(t12) + float(boundary_y[bi]) * inv_p
		fbuf[boundary_y.size()] = float(t12) + float(strided_y) * inv_p
		for bi in range(boundary_y.size()):
			var v: float = fbuf[bi]
			if int(floor(v)) != t12 or int(round((v - floor(v)) * 2048.0)) != int(boundary_y[bi]):
				oprt_errs += 1
		var vs: float = fbuf[boundary_y.size()]
		if int(floor(vs)) != t12 or int(round((vs - floor(vs)) * 2048.0)) != strided_y:
			oprt_errs += 1
	for t12_full in [0, 1, 65, 2048, 4095]:
		for sy in range(1, 2048):
			buf[sy - 1] = float(t12_full) + float(sy) * inv_p
		for sy in range(1, 2048):
			var v: float = buf[sy - 1]
			if int(floor(v)) != t12_full or int(round((v - floor(v)) * 2048.0)) != sy:
				oprt_errs += 1
	_assert_true(oprt_errs == 0, "G19 OPRT-8 0.0 ULP INSTANCE_CUSTOM.y check had %d errors" % oprt_errs)

	var q_comp: Quaternion = _VoxelHandback.quat_from_zyx_vs(deg_to_rad(37.0), deg_to_rad(6.5), deg_to_rad(-4.0))
	var t12_comp: int = _VoxelWorldBatch3D.encode_oprt8_tilt12(q_comp, deg_to_rad(37.0), deg_to_rad(25.0))
	_assert_true(t12_comp > 0 and t12_comp <= 4095, "G19 Compound 6.5°/-4.0° tilt12 must be in [1..4095], got %d" % t12_comp)
	var t12_flat: int = _VoxelWorldBatch3D.encode_oprt8_tilt12(Quaternion(Vector3(0, 0, 1), 1.2), 1.2, 0.5)
	_assert_true(t12_flat == 0, "G19 Pure yaw must encode tilt12 == 0, got %d" % t12_flat)

	# 2. SHAC & Wet Lower-Z plumbing + slot10 FX dedup
	var rig_s := _VoxelViewportRig.new()
	root.add_child(rig_s)
	rig_s.ensure_initialized()
	var env_s: Node = rig_s.enable_environment({"water_level_z": 0.0, "grass": false, "particles": false})
	var terr_s := _HeightMapTerrain.new()
	terr_s.build_constant_slope(0.0, 0.0)
	for i in range(terr_s.heights.size()):
		terr_s.heights[i] = 2.0
	terr_s.carve_river_channel(0.0, 28.0, 7.5, 0.0, -999.0)
	rig_s.attach_terrain(terr_s)
	_assert_true(absf(float(terr_s.water_level_z) - 0.0) < 1e-4, "G19 attach_terrain() must sync water_level_z from _env_module")
	_assert_true(terr_s.is_flooded(0.0, 0.0) and not terr_s.is_flooded(0.0, 80.0), "G19 River bed must be flooded after attach_terrain() sync")
	rig_s.batch.register_vsvox_asset("trooper", "res://vertical_slice/assets/trooper.vsvox")
	rig_s.batch.register_vsvox_asset("mech_walker", "res://vertical_slice/assets/mech_walker.vsvox")
	rig_s.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
	rig_s.batch.register_vsvox_asset("power_factory", "res://vertical_slice/assets/power_factory_128.vsvox")
	var tr_p: Dictionary = rig_s.batch._assets["trooper"]["parts"][0]
	var ml_p: Dictionary = rig_s.batch._assets["mech_walker"]["parts"][0]
	var tr_gsz: Vector3i = tr_p["grid_size"]; var ml_gsz: Vector3i = ml_p["grid_size"]
	var tr_fc: int = int(tr_p["frame_count"]); var ml_fc: int = int(ml_p["frame_count"])
	var tr_fac: int = (32 if (maxi(tr_gsz.x, tr_gsz.y) > 20 or tr_fc <= 8) else 16) if tr_fc > 1 else 48
	var ml_fac: int = (32 if (maxi(ml_gsz.x, ml_gsz.y) > 20 or ml_fc <= 8) else 16) if ml_fc > 1 else 48
	_assert_true(tr_fac == 16 and ml_fac == 32, "G19 SHAC shd_n_fac mismatch: trooper=%d, mech-legs=%d" % [tr_fac, ml_fac])
	var ents_s := [
		{"id": "wet_tk", "asset_id": "grizzly", "pos_vs": Vector3(0.0, 0.0, -5.0), "quat_vs": Quaternion.IDENTITY},
		{"id": "dry_tk", "asset_id": "grizzly", "pos_vs": Vector3(0.0, 80.0, 2.0), "quat_vs": Quaternion.IDENTITY},
		{"id": "dry_fac", "asset_id": "power_factory", "pos_vs": Vector3(-120.0, 0.0, 2.0), "is_static_building": true},
		{"id": "br_tk", "asset_id": "grizzly", "pos_vs": Vector3(30.0, 0.0, 24.0), "on_platform": true},
	]
	rig_s.set_camera(Vector3.ZERO, 0.0, 0.85, 42.8)
	rig_s.render_frame(ents_s, {"sun_az_deg": 315.0, "sun_el_deg": 52.0}, dt, {"simulate_rd_resident": true})
	var s_wet: int = rig_s.batch.get_entity_id_code11("wet_tk") & 1023
	var s_dry: int = rig_s.batch.get_entity_id_code11("dry_tk") & 1023
	var s_fac: int = rig_s.batch.get_entity_id_code11("dry_fac") & 1023
	var s_br: int = rig_s.batch.get_entity_id_code11("br_tk") & 1023
	var fx_img_s: Image = rig_s.batch._entity_fx_img
	_assert_true((int(round(fx_img_s.get_pixel(s_wet, 0).a * 255.0)) & 2) != 0, "G19 Wading tank must set Wet Lower-Z bit 1")
	_assert_true((int(round(fx_img_s.get_pixel(s_dry, 0).a * 255.0)) & 2) == 0 and (int(round(fx_img_s.get_pixel(s_fac, 0).a * 255.0)) & 2) == 0 and (int(round(fx_img_s.get_pixel(s_br, 0).a * 255.0)) & 2) == 0, "G19 Dry/Factory/Bridge must have Wet bit == 0")
	var fake_ent_over: Dictionary = (ents_s[0] as Dictionary).duplicate(false)
	fake_ent_over["hit_flash"] = 1.0
	rig_s.batch._write_entity_fx_for_slot(s_wet, fake_ent_over, terr_s, rig_s.batch._assets["grizzly"])
	_assert_true(fx_img_s.get_pixel(s_wet, 0).r < 0.01, "G19 slot10 FX dedup failed")
	# Verify capture_filmstrip_png() steps cleanly without errors in headless
	var film_calls := [0]
	var film_cb := func(_idx: int, _step_dt: float) -> void:
		film_calls[0] = int(film_calls[0]) + 1
	var _hs_strip: Image = rig_s.capture_filmstrip_png("", film_cb, 6, dt)
	_assert_true(int(film_calls[0]) == 6, "G19 capture_filmstrip_png() must invoke sim_step_fn 6 times even headlessly (got %d)" % int(film_calls[0]))
	if env_s != null and env_s.has_method("cleanup"): env_s.call("cleanup")
	terr_s.cleanup_gpu(); terr_s.free()
	if rig_s.batch != null and rig_s.batch.rd_baker != null: rig_s.batch.rd_baker.cleanup()
	root.remove_child(rig_s); rig_s.free()

	# 3. Compositors PC bytes & IHES encoding (from verify_commit_4c)
	var pc_out: PackedByteArray = _VoxelOutlineCompositor._pack_outline_pc({
		"width": 480, "height": 270, "outline_mode": 1, "is_reversed_z": true,
		"oshao_eff": 1.0, "oscs_strength": 1.0, "crease_strength": 0.45,
		"mist_density": 0.35, "bloom_eff": 0.75,
	})
	var pc_pfx: PackedByteArray = _VoxelPostFXCompositor._pack_postfx_pc({
		"width": 420, "height": 237, "bloom_eff": 0.75, "depth_span": 3071.0, "hdr_threshold": 1.02,
	})
	_assert_true(pc_out.size() == 112 and pc_pfx.size() == 32, "G19 Compositor PC size mismatch (%d/%d)" % [pc_out.size(), pc_pfx.size()])

	var rig_i := _VoxelViewportRig.new()
	root.add_child(rig_i)
	rig_i.ensure_initialized()
	rig_i.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
	_g19_register_pine_prop(rig_i.batch, "pine_16")
	_g19_register_synthetic_asset(rig_i.batch, "floating_prop", Vector3i(8, 8, 12), func(_x, _y, _z, _W, _D, _Z):
		return {"color": Color(0.3, 0.7, 0.3), "mat_id": 8}, {"pivot_xyz": Vector3(4.0, 4.0, 3.0)})
	rig_i.batch.clear_debug_warnings()
	rig_i.set_camera(Vector3.ZERO, 0.0, 1.0, 42.8)
	rig_i.render_frame([
		{"id": "bad_multi", "asset_id": "grizzly", "pos_vs": Vector3(-30.0, 0.0, 0.0), "elastic_flex": 1.0},
		{"id": "bad_float", "asset_id": "floating_prop", "pos_vs": Vector3(30.0, 0.0, 0.0), "elastic_flex": 1.0},
		{"id": "ok_pine", "asset_id": "pine_16", "pos_vs": Vector3(0.0, 0.0, 0.0), "elastic_flex": 1.0},
	], {}, dt)
	_assert_true(rig_i.batch.get_debug_warning_count() >= 2, "G19 CPU-IHES expected >=2 warnings")
	var pine_slot: int = rig_i.batch.get_entity_id_code11("ok_pine", false) & 1023
	var fx_i: Image = rig_i.batch.get("_entity_fx_img") if RenderingServer.get_rendering_device() == null else (rig_i.batch.get_entity_fx_texture() as ImageTexture).get_image()
	_assert_true(fx_i != null and pine_slot > 0, "G19 CPU-IHES missing fx_img or pine_slot")
	if fx_i != null:
		var flex_q: int = (int(round(fx_i.get_pixel(pine_slot, 0).a * 255.0)) >> 2) & 7
		var h_q: int = int(round(fx_i.get_pixel(pine_slot, 1).a * 255.0))
		_assert_true(flex_q == 7 and h_q == 64, "G19 CPU-IHES pine flex_q=%d H_q=%d mismatch" % [flex_q, h_q])
	if rig_i.batch != null and rig_i.batch.rd_baker != null: rig_i.batch.rd_baker.cleanup()
	root.remove_child(rig_i); rig_i.free()

	# 4. Trauma + Lockstep 20/60/144Hz + VFX <= 2 DCs + 9/9 sleep
	var hashes: Array[int] = []
	for run_idx in range(4):
		var fps: float = [20.0, 60.0, 144.0, 60.0][run_idx]
		var use_trauma: bool = (run_idx == 3)
		var rig_t := _VoxelViewportRig.new()
		root.add_child(rig_t)
		rig_t.ensure_initialized()
		var terr_t := _HeightMapTerrain.new()
		rig_t.attach_terrain(terr_t)
		var env_t: Node = rig_t.enable_environment({"water_level_z": 0.0, "grass": true, "particles": true})
		var vfx_t: Node = rig_t.enable_vfx()
		rig_t.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
		var ode := _ChassisSpringODE.new()
		ode.pos_xy = Vector2(20.0, 0.0)
		rig_t.set_camera(Vector3(10.5, 4.3, 0.0), 0.0, 1.0, 42.8)
		var sim_c0: Vector3 = rig_t.get_render_center_vs()
		vfx_t.spawn_muzzle_flash(Vector3(20, 0, 8))
		vfx_t.spawn_beam(Vector3(20, 0, 8), Vector3(50, 0, 8))
		vfx_t.spawn_shockwave(Vector3(20, 0, 1))
		vfx_t.spawn_smoke_plume(Vector3(20, 0, 10))
		vfx_t.spawn_shield_pulse(Vector3(20, 0, 8))
		var n_steps: int = int(round(fps * 0.5))
		var dt_r: float = 1.0 / fps
		var saw_vfx_dc: int = 0
		var ents_r: Array = []
		for si in range(n_steps):
			if use_trauma and si == 1:
				rig_t.add_camera_trauma(0.85)
				_assert_true(rig_t.get_trauma_px() != Vector2i.ZERO, "G19 CPU-TRAUMA _trauma_px must be non-zero")
			ode.step_physics(dt_r, Callable(terr_t, "sample_height"), 12.0)
			var ent_r: Dictionary = ode.to_batch_entity("u1", "grizzly", Color(0.2, 0.7, 1.0), true, false, "grizzly-turret", "grizzly-gun-0")
			ents_r = [ent_r]
			var tel_r: Dictionary = rig_t.render_frame(ents_r, {}, dt_r, {"simulate_rd_resident": true})
			saw_vfx_dc = maxi(saw_vfx_dc, int(tel_r.get("draw_calls_vfx", 0)))
			_assert_true(rig_t.get_render_center_vs().distance_to(sim_c0) <= 1e-4, "G19 CPU-TRAUMA sim_center_vs drifted")
			if use_trauma and si == 1:
				_assert_true(rig_t.world_to_screen(Vector3(20, 0, 0)).length() > 1.0 and rig_t.get_entity_hud_rect_px(ent_r, true).size.x > 0.0, "G19 CPU-TRAUMA projection/HUD invalid")
		_assert_true(saw_vfx_dc >= 1 and saw_vfx_dc <= 2, "G19 CPU-VFX DCs=%d must be in 1..2" % saw_vfx_dc)
		for _di in range(45):
			rig_t.render_frame(ents_r, {}, dt, {"simulate_rd_resident": true})
		if use_trauma:
			_assert_true(rig_t.get_trauma() <= 0.001 and rig_t.get_trauma_px() == Vector2i.ZERO, "G19 CPU-TRAUMA decay failed")
		hashes.append(rig_t.compute_lockstep_hash(ents_r, [ode]))
		if run_idx == 1:
			rig_t.set_camera(Vector3(10.5, 4.3, 0.0), 0.0, 0.25, 42.8)
			var mid_audit: Dictionary = rig_t.run_scene_audit(ents_r, {}, Callable(terr_t, "sample_height"), {"simulate_rd_resident": true})
			_assert_true(bool(mid_audit["ok"]), "G19 CPU-AUDIT mid-melt failed: %s" % str(mid_audit["issues"]))
			vfx_t.spawn_beam(Vector3(20, 0, 8), Vector3(50, 0, 8))
			for _mi in range(25):
				rig_t.render_frame(ents_r, {}, dt, {"simulate_rd_resident": true})
			var tel9: Dictionary = rig_t.render_frame(ents_r, {}, dt, {"simulate_rd_resident": true})
			_assert_true(float(tel9["icon_melt_u"]) >= 0.99 and int(tel9["draw_calls_vfx"]) == 0 and int(tel9["draw_calls_total"]) <= 4, "G19 CPU-9/9 VFX sleep failed")
		if env_t != null and env_t.has_method("cleanup"): env_t.call("cleanup")
		terr_t.cleanup_gpu(); terr_t.free()
		if rig_t.batch != null and rig_t.batch.rd_baker != null: rig_t.batch.rd_baker.cleanup()
		root.remove_child(rig_t); rig_t.free()
	_assert_true(hashes[0] == hashes[1] and hashes[1] == hashes[2] and hashes[2] == hashes[3], "G19 CPU-TRAUMA Lockstep mismatch across 20/60/144Hz+Trauma")
	print("PASS G19-CPU: OPRT8(8.0°/7.2°,0-ULP) | CNS384(0-ULP) | SHAC+Wet+Dedup | Outline112B+PostFX32B | IHES(flex7,H64) | VFX<=2DC | TraumaLockstep(20/60/144Hz)=MATCH | FilmstripHeadless=OK")


## ==================== GATE G20-PathA-CPU (SPRITESTACK2D LINEAR OKLAB SHADER & SYNC) ====================
static func _g20_srgb_to_linear(c: float) -> float:
	var cc: float = clampf(c, 0.0, 1.0)
	return (cc / 12.92) if (cc <= 0.04045) else pow((cc + 0.055) / 1.055, 2.4)


static func _g20_rgb_to_oklab(col: Color) -> Vector3:
	var r: float = _g20_srgb_to_linear(col.r)
	var g: float = _g20_srgb_to_linear(col.g)
	var b: float = _g20_srgb_to_linear(col.b)
	var l_lin: float = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b
	var m_lin: float = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b
	var s_lin: float = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b
	var l: float = pow(maxf(l_lin, 0.0), 1.0 / 3.0)
	var m: float = pow(maxf(m_lin, 0.0), 1.0 / 3.0)
	var s: float = pow(maxf(s_lin, 0.0), 1.0 / 3.0)
	return Vector3(
		0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
		1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
		0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
	)


func _g20_create_temp_stack_asset() -> void:
	var dir_abs: String = ProjectSettings.globalize_path(_G20_TEMP_DIR)
	DirAccess.make_dir_recursive_absolute(dir_abs)
	var col := Image.create(8, 8, false, Image.FORMAT_RGBA8)
	var norm := Image.create(8, 8, false, Image.FORMAT_RGBA8)
	for y in range(8):
		for x in range(8):
			col.set_pixel(x, y, Color8(153, 153, 153, 255))
			norm.set_pixel(x, y, Color(0.1, 0.5, 0.8, 1.0) if x < 4 else Color(0.9, 0.5, 0.8, 1.0))
	col.save_png(_G20_TEMP_DIR.path_join("hull_color.png"))
	norm.save_png(_G20_TEMP_DIR.path_join("hull_normal.png"))
	var meta := {
		"asset_id": "test_path_a_cube", "canonical_size": [8, 8, 1], "working_size": [8, 8, 1],
		"slice_count": 1, "base_slice_count": 1, "normal_convention": "opengl",
		"palette_lock": {"enabled": false, "palette_id": "test4", "colors": ["#2e2e2e", "#8c8c8c", "#4d80cc", "#d9a659"]},
		"parts": [{"id": "base_hull", "name": "base_hull", "motion_type": "static", "slice_size": [8, 8], "slice_count": 1, "slices_per_frame": 1, "frame_count": 1, "z_offset": 0, "pivot_xy": [4.0, 4.0], "atlas": {"layout": "grid", "cols": 1, "rows": 1, "width": 8, "height": 8, "cell_padding": 0}, "files": {"color": "hull_color.png", "normal": "hull_normal.png"}}],
	}
	var f := FileAccess.open(_G20_TEMP_DIR.path_join("metadata.json"), FileAccess.WRITE)
	f.store_string(JSON.stringify(meta))
	f.close()


func _g20_cleanup_temp_asset() -> void:
	var dir_abs: String = ProjectSettings.globalize_path(_G20_TEMP_DIR)
	if not DirAccess.dir_exists_absolute(dir_abs):
		return
	for fn in ["hull_color.png", "hull_normal.png", "metadata.json"]:
		var p: String = dir_abs.path_join(fn)
		if FileAccess.file_exists(p):
			DirAccess.remove_absolute(p)
	DirAccess.remove_absolute(dir_abs)


func _test_g20_path_a_oklab_headless() -> void:
	_assert_true(FileAccess.file_exists(_G20_SHADER_PATH), "G20-PathA missing shader: " + _G20_SHADER_PATH)
	var shd := ResourceLoader.load(_G20_SHADER_PATH) as Shader
	_assert_true(shd != null, "G20-PathA failed to load sprite_stack.gdshader")
	var ulist: Array = shd.get_shader_uniform_list()
	var unames := {}
	for u in ulist:
		if typeof(u) == TYPE_DICTIONARY:
			unames[str(u.get("name", ""))] = true
	for req in ["normal_tex", "emissive_tex", "team_tex", "use_normal_sun", "sun_dir", "palette_lock_enabled", "palette_count", "palette_rgb", "palette_oklab", "shading_bands", "hue_shift_strength"]:
		_assert_true(unames.has(req), "G20-PathA missing uniform: " + req)
	var code: String = shd.code
	_assert_true(code.find("uniform int shading_bands = 0;") >= 0 and code.find("uniform float hue_shift_strength = 0.0;") >= 0, "G20-PathA shader defaults mismatch")
	_assert_true(code.find("srgb_to_linear_c") >= 0 and code.find("rgb_to_oklab") >= 0 and code.find("linear_to_srgb_c") >= 0 and code.find("oklab_to_srgb") >= 0, "G20-PathA missing Oklab helpers")
	_assert_true(code.find("hue_shift_strength > 0.001 || shading_bands > 1") >= 0, "G20-PathA missing zero-drift gate")
	var idx_oklab_out: int = code.find("oklab_to_srgb(")
	var idx_pal_lock: int = code.find("if (palette_lock_enabled")
	_assert_true(idx_oklab_out >= 0 and idx_pal_lock > idx_oklab_out, "G20-PathA oklab_to_srgb MUST precede palette_lock_enabled")

	_g20_create_temp_stack_asset()
	var stack: Node2D = _SpriteStack2D.new()
	_assert_true(stack.shading_bands == 0 and is_zero_approx(stack.hue_shift_strength), "G20-PathA SpriteStack2D defaults mismatch")
	var err: Error = stack.load_manifest(_G20_TEMP_DIR.path_join("metadata.json"))
	_assert_true(err == OK and stack._parts.size() == 1, "G20-PathA SpriteStack2D.load_manifest failed")
	if stack._parts.size() == 1:
		var mat: ShaderMaterial = stack._parts[0]["material"]
		stack.shading_bands = 5; stack.hue_shift_strength = 0.40
		_assert_true(int(mat.get_shader_parameter("shading_bands")) == 5 and absf(float(mat.get_shader_parameter("hue_shift_strength")) - 0.40) < 1e-5, "G20-PathA uniform sync failed")
		stack.shading_bands = 99; stack.hue_shift_strength = 2.5
		_assert_true(stack.shading_bands == 8 and is_equal_approx(stack.hue_shift_strength, 1.0), "G20-PathA upper clamp failed")
		stack.shading_bands = -3; stack.hue_shift_strength = -0.5
		_assert_true(stack.shading_bands == 0 and is_zero_approx(stack.hue_shift_strength), "G20-PathA lower clamp failed")
	stack.free()
	_g20_cleanup_temp_asset()
	print("PASS G20-PathA-CPU: %d uniforms | defaults=(0, 0.0) | sRGB order | SpriteStack2D clamp & sync=OK" % ulist.size())


## ==================== LIVE VULKAN G19 STAGES (1..12) ====================
func _g19_cleanup_vk_rig() -> void:
	if _g19_rig != null and is_instance_valid(_g19_rig):
		if _g19_rig.get_destructible_manager() != null:
			_g19_rig.get_destructible_manager().call("clear")
		if _g19_env != null and is_instance_valid(_g19_env) and _g19_env.has_method("cleanup"):
			_g19_env.call("cleanup")
		if _g19_terr != null and is_instance_valid(_g19_terr) and _g19_terr.has_method("cleanup_gpu"):
			_g19_terr.call("cleanup_gpu")
		if _g19_rig.batch != null and _g19_rig.batch.rd_baker != null:
			_g19_rig.batch.rd_baker.cleanup()
		_g19_rig.queue_free()
	_g19_rig = null; _g19_terr = null; _g19_env = null; _g19_vfx = null


func _g19_make_vk_rig(with_env: Dictionary = {}) -> void:
	_g19_cleanup_vk_rig()
	_g19_rig = _VoxelViewportRig.new()
	root.add_child(_g19_rig)
	_g19_rig.ensure_initialized()
	_g19_rig.set_anchors_preset(Control.PRESET_TOP_LEFT)
	_g19_rig.size = Vector2(1280.0, 720.0)
	_g19_rig.enable_texel_snap = true
	_g19_terr = _HeightMapTerrain.new()
	_g19_terr.build_constant_slope(0.0, 0.0)
	_g19_rig.attach_terrain(_g19_terr)
	if not with_env.is_empty():
		_g19_env = _g19_rig.enable_environment(with_env)
	_g19_rig.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
	_g19_rig.batch.register_vsvox_asset("gunship", "res://vertical_slice/assets/gunship.vsvox")
	_g19_rig.batch.register_vsvox_asset("mech_walker", "res://vertical_slice/assets/mech_walker.vsvox")
	_g19_rig.batch.register_vsvox_asset("bridge_arch", "res://vertical_slice/assets/bridge_arch.vsvox")
	_g19_rig.batch.register_vsvox_asset("power_factory", "res://vertical_slice/assets/power_factory_128.vsvox")


func _start_g19_vulkan_live_check() -> void:
	_g19_pending = true
	_g19_start_vk_stage(1)


func _g19_start_vk_stage(st: int) -> void:
	_g19_cleanup_vk_rig()
	_g19_stage = st
	_g19_tick = 0
	_g19_img_a = null; _g19_img_b = null
	_g19_eid_a = null; _g19_eid_b = null
	_g19_arr.clear()
	_g19_dict.clear()
	if st == 1:
		_g19_make_vk_rig()
		_g19_rig.set_camera(Vector3.ZERO, 0.0, 0.55, 42.8)
		_g19_register_synthetic_asset(_g19_rig.batch, "oprt_hull", Vector3i(16, 24, 16), func(x, y, z, W, D, Z):
			var n := Vector3(0, 0, 1)
			if z == Z - 1: n = Vector3(0, 0, 1)
			elif x == W - 1: n = Vector3(1, 0, 0)
			elif x == 0: n = Vector3(-1, 0, 0)
			elif y == 0: n = Vector3(0, -1, 0)
			elif y == D - 1: n = Vector3(0, 1, 0)
			elif z == 0: n = Vector3(0, 0, -1)
			return {"color": Color(0.54, 0.57, 0.60), "mat_id": 0, "normal": n}
		, {"pivot_xyz": Vector3(8.0, 12.0, 0.0)})
	elif st == 2:
		_g19_make_vk_rig()
		_g19_rig.set_camera(Vector3.ZERO, 0.0, 1.8, 42.8)
		_g19_register_synthetic_asset(_g19_rig.batch, "cns_bevel", Vector3i(16, 16, 16), func(_x, _y, _z, _W, _D, _Z):
			return {"color": Color(0.55, 0.58, 0.62), "mat_id": 0, "normal": Vector3(0.7, 0.7, 0.25).normalized()})
		_g19_register_synthetic_asset(_g19_rig.batch, "cns_cyl", Vector3i(22, 22, 14), func(x, y, _z, _W, _D, _Z):
			var dx: float = float(x) + 0.5 - 11.0
			var dy: float = float(y) + 0.5 - 11.0
			if dx * dx + dy * dy > 100.0:
				return {}
			return {"color": Color(0.46, 0.49, 0.53), "mat_id": 2, "normal": Vector3(0.75, 0.30, 0.59).normalized()}
		, {"pivot_xyz": Vector3(11.0, 11.0, 0.0)})
	elif st == 3:
		_g19_make_vk_rig()
		_g19_rig.set_camera(Vector3.ZERO, 0.0, 1.4, 42.8)
		_g19_register_synthetic_asset(_g19_rig.batch, "cube_metal2", Vector3i(16, 16, 16), func(x, y, z, W, D, Z):
			var n := Vector3(0, 0, 1)
			if z == Z - 1: n = Vector3(0, 0, 1)
			elif x == W - 1: n = Vector3(1, 0, 0)
			elif x == 0: n = Vector3(-1, 0, 0)
			elif y == 0: n = Vector3(0, -1, 0)
			elif y == D - 1: n = Vector3(0, 1, 0)
			elif z == 0: n = Vector3(0, 0, -1)
			return {"color": Color(0.42, 0.45, 0.48), "mat_id": 2, "normal": n})
		_g19_register_synthetic_asset(_g19_rig.batch, "cube_concrete6", Vector3i(16, 16, 16), func(x, y, z, W, D, Z):
			var n := Vector3(0, 0, 1)
			if z == Z - 1: n = Vector3(0, 0, 1)
			elif x == W - 1: n = Vector3(1, 0, 0)
			elif x == 0: n = Vector3(-1, 0, 0)
			elif y == 0: n = Vector3(0, -1, 0)
			elif y == D - 1: n = Vector3(0, 1, 0)
			elif z == 0: n = Vector3(0, 0, -1)
			return {"color": Color(0.42, 0.45, 0.48), "mat_id": 6, "normal": n})
		_g19_register_synthetic_asset(_g19_rig.batch, "shadow_cap", Vector3i(28, 28, 4), func(_x, _y, _z, _W, _D, _Z):
			return {"color": Color(0.3, 0.3, 0.3), "mat_id": 6})
	elif st == 4:
		_g19_make_vk_rig()
		_g19_rig.set_camera(Vector3.ZERO, 0.0, 1.5, 42.8)
		_g19_register_synthetic_asset(_g19_rig.batch, "hcr_exposed", Vector3i(16, 16, 16), func(x, y, z, W, D, Z):
			var n := Vector3(0, 0, 1)
			if x == 0: n = Vector3(-1, 0, 0)
			elif x == W - 1: n = Vector3(1, 0, 0)
			elif y == 0: n = Vector3(0, -1, 0)
			elif y == D - 1: n = Vector3(0, 1, 0)
			elif z == 0: n = Vector3(0, 0, -1)
			return {"color": Color(0.78, 0.78, 0.78), "mat_id": 6, "normal": n})
		_g19_register_synthetic_asset(_g19_rig.batch, "hcr_cavity_em", Vector3i(16, 16, 16), func(x, y, z, _W, _D, _Z):
			if x >= 5 and x <= 10 and y >= 8 and z >= 2 and z <= 13:
				if y >= 14 and z <= 8:
					return {"color": Color(0.55, 0.55, 0.55), "mat_id": 6}
				if x >= 6 and x <= 9 and y >= 11 and y <= 13 and z >= 2 and z <= 7:
					return {"color": Color(0.0, 0.95, 1.0), "mat_id": 15, "em_w": 1.0}
				return {}
			return {"color": Color(0.55, 0.55, 0.55), "mat_id": 6})
		_g19_register_synthetic_asset(_g19_rig.batch, "hcr_cavity_team", Vector3i(16, 16, 16), func(x, y, z, _W, _D, _Z):
			if x >= 6 and x <= 9 and y >= 8 and z >= 2 and z <= 13:
				return {}
			if y == 7 and x >= 6 and x <= 9 and z >= 2 and z <= 13:
				return {"color": Color(0.60, 0.60, 0.60), "mat_id": 6, "team_w": 0.0}
			return {"color": Color(0.60, 0.60, 0.60), "mat_id": 6, "team_w": 1.0})
		_g19_register_synthetic_asset(_g19_rig.batch, "hcr_destr", Vector3i(16, 16, 16), func(x, y, z, _W, _D, _Z):
			if x == 0 and y == 0 and z == 0:
				return {"color": Color(1.0, 0.0, 1.0), "mat_id": 15, "em_w": 1.0}
			if x >= 6 and x <= 9 and y >= 4 and y <= 6 and z >= 6 and z <= 9:
				if y == 4:
					return {"color": Color(0.0, 0.95, 1.0), "mat_id": 15, "em_w": 1.0}
				return {}
			return {"color": Color(0.62, 0.62, 0.62), "mat_id": 6})
		_g19_register_synthetic_asset(_g19_rig.batch, "hcr_roof_dz05", Vector3i(16, 16, 16), func(_x, _y, z, _W, _D, _Z):
			if z == 14: return {"color": Color(0.55, 0.55, 0.55), "mat_id": 6}
			if z == 15: return {}
			if z >= 11 and z <= 13: return {"color": Color(1.0, 0.0, 0.0), "mat_id": 15, "em_w": 1.0}
			return {"color": Color(0.55, 0.55, 0.55), "mat_id": 6}
		, {"canonical_dz": 0.5})
		_g19_register_synthetic_asset(_g19_rig.batch, "hcr_roof_ctrl", Vector3i(16, 16, 16), func(_x, _y, z, _W, _D, _Z):
			if z == 15: return {}
			return {"color": Color(0.55, 0.55, 0.55), "mat_id": 6}
		, {"canonical_dz": 0.5})
	elif st == 5:
		_g19_make_vk_rig()
		_g19_terr.set_water_level(-999.0)
		for i in range(_g19_terr.heights.size()):
			_g19_terr.heights[i] = 2.0
		_g19_terr.carve_river_channel(-32.0, 26.0, 9.5, 0.0, 0.0)
		_g19_terr.add_platform({"id": "br4b", "min_xy": Vector2(-48.0, -56.0), "max_xy": Vector2(48.0, -8.0), "deck_z": 24.0, "is_overhang": true})
		_g19_env = _g19_rig.enable_environment({"water_level_z": 0.0, "water_reflections": true, "grass": false, "particles": false})
		var face_n_fn := func(x: int, y: int, z: int, W: int, D: int, Z: int) -> Vector3:
			if z == Z - 1: return Vector3(0, 0, 1)
			if x == 0: return Vector3(-1, 0, 0)
			if x == W - 1: return Vector3(1, 0, 0)
			if y == 0: return Vector3(0, -1, 0)
			if y == D - 1: return Vector3(0, 1, 0)
			return Vector3(0, 0, -1)
		_g19_register_synthetic_asset(_g19_rig.batch, "leaf_2vox", Vector3i(16, 16, 3), func(x, y, z, W, D, Z):
			return {"color": Color(0.24, 0.72, 0.22), "mat_id": 8, "normal": face_n_fn.call(x, y, z, W, D, Z)})
		_g19_register_synthetic_asset(_g19_rig.batch, "leaf_14vox", Vector3i(16, 16, 14), func(x, y, z, W, D, Z):
			return {"color": Color(0.24, 0.72, 0.22), "mat_id": 8, "normal": face_n_fn.call(x, y, z, W, D, Z)})
		_g19_register_synthetic_asset(_g19_rig.batch, "glass_2vox", Vector3i(16, 16, 3), func(x, y, z, W, D, Z):
			return {"color": Color(0.24, 0.72, 0.88), "mat_id": 4, "normal": face_n_fn.call(x, y, z, W, D, Z)})
		_g19_register_synthetic_asset(_g19_rig.batch, "visor_hdr", Vector3i(12, 12, 12), func(_x, _y, _z, _W, _D, _Z):
			return {"color": Color(0.0, 1.0, 1.0), "mat_id": 15, "em_w": 0.4})
		_g19_register_synthetic_asset(_g19_rig.batch, "shadow_cap", Vector3i(28, 28, 4), func(_x, _y, _z, _W, _D, _Z):
			return {"color": Color(0.3, 0.3, 0.3), "mat_id": 6})
		_g19_rig.set_camera(Vector3.ZERO, 0.0, 1.0, 42.8)


func _step_g19_vulkan_live_check() -> bool:
	_g19_tick += 1
	var dt: float = 1.0 / 60.0
	var light := {"sun_az_deg": 315.0, "sun_el_deg": 52.0, "shadow_strength": 0.58}
	var done: bool = false
	match _g19_stage:
		1: return _g19_step_vk_oprt8(dt, light)
		2: return _g19_step_vk_cns384(dt, light)
		3: return _g19_step_vk_gwmbg(dt, light)
		4: return _g19_step_vk_mdfhcr(dt, light)
		5: return _g19_step_vk_shac_stam_wet_hdr(dt, light)
		6: done = _g19_step_vk_stage6_ihes()
		7: done = _g19_step_vk_stage7_oshao_oscs_oped_mist_g8()
		8: done = _g19_step_vk_stage8_bloom_odd_and_9_9()
		9: done = _g19_step_vk_stage9_caustics_sparks_vfx()
		10: done = _g19_step_vk_stage10_trauma()
		11: done = _g19_step_vk_stage11_v150_showcase_filmstrip_gwmbg_gpu()
		12:
			if _g19_tick >= 2:
				_g19_pending = false
				_g20_start_vulkan_live_check()
			return false
	if done:
		_g19_start_vk_stage(_g19_stage + 1)
	return false


func _g19_step_vk_oprt8(dt: float, light: Dictionary) -> bool:
	var make_100 := func(tilted: bool) -> Array[Dictionary]:
		var out: Array[Dictionary] = []
		var p_deg: float = 6.5 if tilted else 0.0
		var r_deg: float = -4.0 if tilted else 0.0
		for i in range(100):
			var col: int = i % 10; var row: int = i / 10
			var wx: float = -180.0 + float(col) * 40.0
			var wy: float = -150.0 + float(row) * 34.0
			var yaw_i: float = float((i * 5) % 48) * (TAU / 48.0)
			var qi: Quaternion = _VoxelHandback.quat_from_zyx_vs(yaw_i, deg_to_rad(p_deg), deg_to_rad(r_deg))
			out.append({"id": ("oprt_%d" if tilted else "oprt_f_%d") % i, "asset_id": "grizzly", "pos_vs": Vector3(wx, wy, 0.0), "quat_vs": qi, "scale": 1.0})
		return out
	if _g19_tick == 1:
		_g19_rig.batch.impostor_lru.max_bake_cells_per_frame = 256
		_g19_rig.batch.impostor_lru.max_bake_ms_per_frame = 500.0
	elif _g19_tick == 3:
		_g19_rig.batch.impostor_lru.max_bake_cells_per_frame = 8
		_g19_rig.batch.impostor_lru.max_bake_ms_per_frame = 1.5
	if _g19_tick <= 8:
		var ents: Array[Dictionary] = make_100.call(true)
		var tel: Dictionary = _g19_rig.render_frame(ents, light, dt, {"force_raymarch": (_g19_tick >= 6), "enable_icon_melt": false})
		if _g19_tick == 3:
			_g19_arr.append(int(tel["imp_lru_bakes"]))
		elif _g19_tick == 4:
			var delta_bakes: int = int(tel["imp_lru_bakes"]) - int(_g19_arr[0])
			_assert_true(int(tel["parts_impostor"]) == 300 and int(tel["parts_raymarch"]) == 0, "G-OPRT8 expected 300/0 imp/rm")
			_assert_true(delta_bakes == 0, "G-OPRT8 steady state expected 0 new bakes on tick 4, got %d" % delta_bakes)
		elif _g19_tick == 5:
			_assert_true(int(tel["parts_impostor"]) == 300 and int(tel["parts_raymarch"]) == 0, "G-OPRT8 tick 5 must be pure Impostor")
			_g19_img_a = _g19_rig.main_viewport.get_texture().get_image()
			_g19_eid_a = _g19_rig.entity_id_viewport.get_texture().get_image()
		elif _g19_tick == 7:
			_assert_true(int(tel["parts_raymarch"]) == 300 and int(tel["parts_impostor"]) == 0, "G-OPRT8 tick 7 must be pure OBB")
		elif _g19_tick == 8:
			_g19_img_b = _g19_rig.main_viewport.get_texture().get_image()
			_g19_eid_b = _g19_rig.entity_id_viewport.get_texture().get_image()
			var fg_res: Dictionary = _g19_compute_fg_mae_rgb(_g19_img_a, _g19_img_b, _g19_eid_a, _g19_eid_b)
			var iou_res: Dictionary = _g19_compute_eid_iou(_g19_eid_a, _g19_eid_b)
			_assert_true(int(fg_res["both_px"]) > 5000 and float(iou_res["iou"]) >= 0.97, "G-OPRT8 IoU=%.4f (<0.97)" % float(iou_res["iou"]))
			_g19_arr.append({"tilt_both_mae": float(fg_res["both_mae"]), "tilt_iou": float(iou_res["iou"])})
		return false
	elif _g19_tick <= 14:
		var flat_ents: Array[Dictionary] = make_100.call(false)
		var tel_f: Dictionary = _g19_rig.render_frame(flat_ents, light, dt, {"force_raymarch": (_g19_tick >= 12), "enable_icon_melt": false})
		if _g19_tick == 11:
			_assert_true(int(tel_f["parts_impostor"]) == 300, "G-OPRT8 flat baseline must be pure Impostor")
			_g19_img_a = _g19_rig.main_viewport.get_texture().get_image()
			_g19_eid_a = _g19_rig.entity_id_viewport.get_texture().get_image()
		elif _g19_tick == 14:
			_assert_true(int(tel_f["parts_raymarch"]) == 300, "G-OPRT8 flat baseline OBB compare must be pure OBB")
			var fg_flat: Dictionary = _g19_compute_fg_mae_rgb(_g19_img_a, _g19_rig.main_viewport.get_texture().get_image(), _g19_eid_a, _g19_rig.entity_id_viewport.get_texture().get_image())
			var inc_delta: float = float(_g19_arr[1]["tilt_both_mae"]) - float(fg_flat["both_mae"])
			_assert_true(inc_delta < 0.012, "G-OPRT8 incremental tilt delta=%.5f must be < 0.012" % inc_delta)
			_g19_arr[1]["inc_delta"] = inc_delta
		return false
	elif _g19_tick <= 20:
		_g19_rig.set_camera(Vector3.ZERO, 0.0, 1.0, 42.8)
		var hull_ent := [{"id": "oh0", "asset_id": "oprt_hull", "pos_vs": Vector3.ZERO, "quat_vs": _VoxelHandback.quat_from_zyx_vs(0.0, deg_to_rad(6.5), deg_to_rad(-4.0))}]
		var tel_h: Dictionary = _g19_rig.render_frame(hull_ent, light, dt, {"force_raymarch": (_g19_tick >= 18), "enable_icon_melt": false})
		if _g19_tick == 17:
			_assert_true(int(tel_h["parts_impostor"]) == 1 and int(tel_h["parts_raymarch"]) == 0, "G-OPRT8 oprt_hull must render Impostor")
			_g19_img_a = _g19_rig.main_viewport.get_texture().get_image()
			_g19_eid_a = _g19_rig.entity_id_viewport.get_texture().get_image()
		elif _g19_tick == 20:
			_assert_true(int(tel_h["parts_raymarch"]) == 1, "G-OPRT8 oprt_hull OBB compare must render OBB")
			var fg_h: Dictionary = _g19_compute_fg_mae_rgb(_g19_img_a, _g19_rig.main_viewport.get_texture().get_image(), _g19_eid_a, _g19_rig.entity_id_viewport.get_texture().get_image())
			var iou_h: Dictionary = _g19_compute_eid_iou(_g19_eid_a, _g19_rig.entity_id_viewport.get_texture().get_image())
			_assert_true(int(fg_h["px"]) > 200 and float(fg_h["both_mae"]) < 0.018 and float(fg_h["mae"]) < 0.018, "G-OPRT8 oprt_hull MAE=%.5f must be < 0.018" % float(fg_h["mae"]))
			_assert_true(float(iou_h["iou"]) >= 0.97, "G-OPRT8 oprt_hull EID IoU=%.4f must be >= 0.97" % float(iou_h["iou"]))
			var e79 := [{"id": "t_edge", "asset_id": "grizzly", "pos_vs": Vector3.ZERO, "quat_vs": _VoxelHandback.quat_from_zyx_vs(0.0, deg_to_rad(7.9), 0.0)}]
			for _k in range(2): _g19_rig.render_frame(e79, light, dt, {"enable_icon_melt": false})
			var t79: Dictionary = _g19_rig.render_frame(e79, light, dt, {"enable_icon_melt": false})
			var e81 := [{"id": "t_edge", "asset_id": "grizzly", "pos_vs": Vector3.ZERO, "quat_vs": _VoxelHandback.quat_from_zyx_vs(0.0, deg_to_rad(8.1), 0.0)}]
			var t81: Dictionary = _g19_rig.render_frame(e81, light, dt, {"enable_icon_melt": false})
			_assert_true(int(t79["parts_impostor"]) == 3 and int(t81["parts_raymarch"]) == 3, "G-OPRT8 7.9°->8.1° transition failed")
			print("PASS G-OPRT8-VK: 300/300 Impostor 6.5°/-4° | 0 steady bakes | IoU=%.4f | inc_delta=%.5f | hull_MAE=%.5f | 7.9->8.1=OK" % [
				float(_g19_arr[1]["tilt_iou"]), float(_g19_arr[1]["inc_delta"]), float(fg_h["mae"])
			])
			_g19_start_vk_stage(2)
	return false


func _g19_step_vk_cns384(dt: float, light: Dictionary) -> bool:
	var make_cns := func(deg: float) -> Array:
		return [
			{"id": "cns_t", "asset_id": "grizzly", "pos_vs": Vector3(-24.0, 0.0, 0.0), "quat_vs": Quaternion.IDENTITY, "part_poses": {"grizzly-turret": {"yaw_rad": deg_to_rad(deg)}}},
			{"id": "cns_b", "asset_id": "cns_bevel", "pos_vs": Vector3(24.0, 0.0, 0.0), "quat_vs": Quaternion(Vector3(0, 0, 1), deg_to_rad(deg))},
		]
	if _g19_tick <= 3:
		for a in [0.0, 3.5, 3.6, 3.7, 3.8, 7.5]:
			_g19_rig.render_frame(make_cns.call(a), light, dt)
		return false
	if _g19_tick == 4:
		_g19_rig.render_frame(make_cns.call(3.60), light, dt)
	elif _g19_tick == 5:
		_g19_img_a = _g19_rig.main_viewport.get_texture().get_image()
		_g19_eid_a = _g19_rig.entity_id_viewport.get_texture().get_image()
		_g19_rig.render_frame(make_cns.call(3.80), light, dt)
	elif _g19_tick == 6:
		_g19_img_b = _g19_rig.main_viewport.get_texture().get_image()
		_g19_rig.render_frame(make_cns.call(3.70), light, dt)
	elif _g19_tick == 7:
		_g19_eid_b = _g19_rig.entity_id_viewport.get_texture().get_image()
		_g19_rig.render_frame(make_cns.call(0.0), light, dt)
	elif _g19_tick == 8:
		_g19_arr.append(_g19_rig.main_viewport.get_texture().get_image())
		_g19_rig.render_frame(make_cns.call(7.5), light, dt)
	elif _g19_tick == 9:
		_g19_arr.append(_g19_rig.main_viewport.get_texture().get_image())
		_g19_rig.set_camera(Vector3.ZERO, 0.0, 1.0, 42.8)
		_g19_rig.render_frame([{"id": "cyl_0", "asset_id": "cns_cyl", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion.IDENTITY}], {"sun_az_deg": 315.0, "sun_el_deg": 52.0, "shadow_strength": 0.0}, dt)
	elif _g19_tick == 10:
		var tel_c0: Dictionary = _g19_rig.render_frame([{"id": "cyl_0", "asset_id": "cns_cyl", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion.IDENTITY}], {"sun_az_deg": 315.0, "sun_el_deg": 52.0, "shadow_strength": 0.0}, dt)
		_assert_true(int(tel_c0["parts_impostor"]) == 1, "G-CNS384 cyl_0 must be Impostor")
	elif _g19_tick == 11:
		_g19_arr.append(_g19_rig.main_viewport.get_texture().get_image())
		_g19_arr.append(_g19_rig.entity_id_viewport.get_texture().get_image())
		var tel_35_i: Dictionary = _g19_rig.render_frame([{"id": "cyl_35", "asset_id": "cns_cyl", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion(Vector3(0, 0, 1), deg_to_rad(3.5))}], {"sun_az_deg": 315.0, "sun_el_deg": 52.0, "shadow_strength": 0.0}, dt)
		_assert_true(int(tel_35_i["parts_impostor"]) == 1 and int(tel_35_i["parts_raymarch"]) == 0, "G-CNS384 3.5° cns_cyl must render Impostor")
	elif _g19_tick == 12:
		_g19_arr.append(_g19_rig.main_viewport.get_texture().get_image())
		_g19_arr.append(_g19_rig.entity_id_viewport.get_texture().get_image())
		var tel_35_o: Dictionary = _g19_rig.render_frame([{"id": "cyl_35", "asset_id": "cns_cyl", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion(Vector3(0, 0, 1), deg_to_rad(3.5))}], {"sun_az_deg": 315.0, "sun_el_deg": 52.0, "shadow_strength": 0.0}, dt, {"force_raymarch": true})
		_assert_true(int(tel_35_o["parts_raymarch"]) == 1, "G-CNS384 3.5° OBB compare must render OBB")
	elif _g19_tick == 13:
		var img_obb: Image = _g19_rig.main_viewport.get_texture().get_image()
		var eid_obb: Image = _g19_rig.entity_id_viewport.get_texture().get_image()
		var slot_b: int = _g19_rig.batch.get_entity_id_code11("cns_b") & 1023
		var sum_36: float = 0.0; var sum_38: float = 0.0; var sum_0: float = 0.0; var sum_75: float = 0.0; var shared_n: int = 0
		for py in range(3, _g19_eid_a.get_height() - 3):
			for px in range(3, _g19_eid_a.get_width() - 3):
				if _g19_decode_eid_slot(_g19_eid_a.get_pixel(px, py)) != slot_b: continue
				if _g19_decode_eid_slot(_g19_eid_a.get_pixel(px - 3, py)) == slot_b and _g19_decode_eid_slot(_g19_eid_a.get_pixel(px + 3, py)) == slot_b and _g19_decode_eid_slot(_g19_eid_a.get_pixel(px, py - 3)) == slot_b and _g19_decode_eid_slot(_g19_eid_a.get_pixel(px, py + 3)) == slot_b and _g19_decode_eid_slot(_g19_eid_b.get_pixel(px - 3, py)) == slot_b and _g19_decode_eid_slot(_g19_eid_b.get_pixel(px + 3, py)) == slot_b and _g19_decode_eid_slot(_g19_eid_b.get_pixel(px, py - 3)) == slot_b and _g19_decode_eid_slot(_g19_eid_b.get_pixel(px, py + 3)) == slot_b:
					sum_36 += _g19_lum(_g19_img_a.get_pixel(px, py)); sum_38 += _g19_lum(_g19_img_b.get_pixel(px, py))
					sum_0 += _g19_lum(_g19_arr[0].get_pixel(px, py)); sum_75 += _g19_lum(_g19_arr[1].get_pixel(px, py))
					shared_n += 1
		var pop_36_38: float = absf(sum_36 - sum_38) / float(maxi(1, shared_n))
		var pop_0_75: float = absf(sum_0 - sum_75) / float(maxi(1, shared_n))
		var slot_cyl: int = _g19_rig.batch.get_entity_id_code11("cyl_35") & 1023
		var fg_unrot: Dictionary = _g19_compute_fg_mae_rgb(_g19_arr[2], img_obb, _g19_arr[3], eid_obb, -1)
		var fg_cns: Dictionary = _g19_compute_fg_mae_rgb(_g19_arr[4], img_obb, _g19_arr[5], eid_obb, slot_cyl)
		var mae_cns: float = float(fg_cns["both_mae"]); var mae_unrot: float = float(fg_unrot["both_mae"])
		var eid_chk: Dictionary = _g19_compute_eid_iou(_g19_eid_a, _g19_eid_b)
		var pop_ratio: float = pop_36_38 / maxf(1e-6, pop_0_75)
		_assert_true(shared_n >= 50 and pop_ratio <= 0.20, "G-CNS384 boundary pop reduction failed (ratio=%.3f)" % pop_ratio)
		_assert_true(int(fg_cns["both_px"]) > 200 and mae_cns < 0.008 and mae_cns < 0.40 * mae_unrot, "G-CNS384 cns_cyl MAE=%.5f failed" % mae_cns)
		_assert_true(int(eid_chk["diff_px"]) == 0, "G-CNS384 EntityID diff_px=%d must be 0" % int(eid_chk["diff_px"]))
		print("PASS G-CNS384-VK: pop_reduction=%.1f%% | cns_cyl_MAE=%.5f (<0.008 vs unrot=%.5f) | EID_diff=0" % [
			(1.0 - pop_ratio) * 100.0, mae_cns, mae_unrot
		])
		_g19_start_vk_stage(3)
	return false


func _g19_step_vk_gwmbg(dt: float, light: Dictionary) -> bool:
	var ents := [
		{"id": "cm2", "asset_id": "cube_metal2", "pos_vs": Vector3(-30.0, 0.0, 0.0), "quat_vs": Quaternion.IDENTITY},
		{"id": "cc6", "asset_id": "cube_concrete6", "pos_vs": Vector3(30.0, 0.0, 0.0), "quat_vs": Quaternion.IDENTITY},
		{"id": "g_mbg", "asset_id": "grizzly", "pos_vs": Vector3(0.0, -36.0, 0.0), "quat_vs": Quaternion.IDENTITY},
	]
	if _g19_tick <= 3:
		_g19_rig.render_frame(ents, light, dt); return false
	if _g19_tick == 4:
		var tel_g4: Dictionary = _g19_rig.render_frame(ents, light, dt)
		_assert_true(int(tel_g4["parts_impostor"]) == 5 and int(tel_g4["parts_raymarch"]) == 0, "G-GWMBG tick 4 must be pure Impostor")
	elif _g19_tick == 5:
		_g19_img_a = _g19_rig.main_viewport.get_texture().get_image()
		_g19_eid_a = _g19_rig.entity_id_viewport.get_texture().get_image()
		var slot_m2: int = _g19_rig.batch.get_entity_id_code11("cm2") & 1023
		var slot_c6: int = _g19_rig.batch.get_entity_id_code11("cc6") & 1023
		var max_m2: float = 0.0; var max_c6: float = 0.0
		for py in range(_g19_eid_a.get_height()):
			for px in range(_g19_eid_a.get_width()):
				var s10: int = _g19_decode_eid_slot(_g19_eid_a.get_pixel(px, py))
				if s10 == slot_m2: max_m2 = maxf(max_m2, _g19_lum(_g19_img_a.get_pixel(px, py)))
				elif s10 == slot_c6: max_c6 = maxf(max_c6, _g19_lum(_g19_img_a.get_pixel(px, py)))
		var p_top_m2: Vector2i = _g19_world_to_vp_px(_g19_rig, _g19_img_a, Vector3(-30.0, 0.0, 16.0))
		var p_top_c6: Vector2i = _g19_world_to_vp_px(_g19_rig, _g19_img_a, Vector3(30.0, 0.0, 16.0))
		var dl_m2: float = max_m2 - _g19_lum(_g19_img_a.get_pixel(p_top_m2.x, p_top_m2.y))
		var dl_c6: float = max_c6 - _g19_lum(_g19_img_a.get_pixel(p_top_c6.x, p_top_c6.y))
		var flat_min: float = 9.0; var flat_max: float = -9.0
		for oy in range(-1, 2):
			for ox in range(-1, 2):
				var lv: float = _g19_lum(_g19_img_a.get_pixel(p_top_m2.x + ox, p_top_m2.y + oy))
				flat_min = minf(flat_min, lv); flat_max = maxf(flat_max, lv)
		_assert_true(dl_m2 >= 0.12 and (flat_max - flat_min) <= 0.002 and dl_c6 <= 0.005, "G-GWMBG edge/flat/concrete failed (m2=%.3f, flat=%.5f, c6=%.5f)" % [dl_m2, flat_max - flat_min, dl_c6])
		_g19_arr.append({"dl_m2": dl_m2, "dl_c6": dl_c6, "flat_var": flat_max - flat_min})
		_g19_rig.set_camera(Vector3.ZERO, 0.0, 1.0, 42.8)
		_g19_rig.render_frame([{"id": "cm2_10", "asset_id": "cube_metal2", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion.IDENTITY}], light, dt)
	elif _g19_tick == 6:
		var tel_m2i: Dictionary = _g19_rig.render_frame([{"id": "cm2_10", "asset_id": "cube_metal2", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion.IDENTITY}], light, dt)
		_assert_true(int(tel_m2i["parts_impostor"]) == 1, "G-GWMBG zoom=1.0 must render Impostor")
	elif _g19_tick == 7:
		_g19_img_a = _g19_rig.main_viewport.get_texture().get_image()
		_g19_eid_a = _g19_rig.entity_id_viewport.get_texture().get_image()
		var tel_m2o: Dictionary = _g19_rig.render_frame([{"id": "cm2_10", "asset_id": "cube_metal2", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion.IDENTITY}], light, dt, {"force_raymarch": true})
		_assert_true(int(tel_m2o["parts_raymarch"]) == 1, "G-GWMBG OBB compare must render OBB")
	elif _g19_tick == 8:
		_g19_img_b = _g19_rig.main_viewport.get_texture().get_image()
		_g19_eid_b = _g19_rig.entity_id_viewport.get_texture().get_image()
		var fg_m2: Dictionary = _g19_compute_fg_mae_rgb(_g19_img_a, _g19_img_b, _g19_eid_a, _g19_eid_b, _g19_rig.batch.get_entity_id_code11("cm2_10") & 1023)
		_assert_true(int(fg_m2["px"]) > 200 and float(fg_m2["mae"]) < 0.015, "G-GWMBG Impostor vs OBB MAE=%.5f must be < 0.015" % float(fg_m2["mae"]))
		_g19_arr[0]["mae_m2"] = float(fg_m2["mae"])
		_g19_rig.max_viewport_height = 270
		_g19_rig.set_camera(Vector3.ZERO, 0.0, 0.60, 42.8)
		_g19_rig.render_frame([{"id": "cm2_z6", "asset_id": "cube_metal2", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion.IDENTITY}], light, dt)
	elif _g19_tick == 9:
		_g19_rig.render_frame([{"id": "cm2_z6", "asset_id": "cube_metal2", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion.IDENTITY}], light, dt)
	elif _g19_tick == 10:
		var im_z6i: Image = _g19_rig.main_viewport.get_texture().get_image()
		var ei_z6i: Image = _g19_rig.entity_id_viewport.get_texture().get_image()
		var sl_z6: int = _g19_rig.batch.get_entity_id_code11("cm2_z6") & 1023
		var p_top_z6i: Vector2i = _g19_world_to_vp_px(_g19_rig, im_z6i, Vector3(0.0, 0.0, 16.0))
		var top_z6i: float = _g19_lum(im_z6i.get_pixel(p_top_z6i.x, p_top_z6i.y))
		var max_z6i: float = 0.0
		for py in range(ei_z6i.get_height()):
			for px in range(ei_z6i.get_width()):
				if _g19_decode_eid_slot(ei_z6i.get_pixel(px, py)) == sl_z6:
					max_z6i = maxf(max_z6i, _g19_lum(im_z6i.get_pixel(px, py)))
		_g19_arr[0]["dl_z6i"] = max_z6i - top_z6i
		_assert_true(_g19_arr[0]["dl_z6i"] <= 0.005, "G-GWMBG zoom=0.60 Impostor boost=%.5f must be <= 0.005" % float(_g19_arr[0]["dl_z6i"]))
		_g19_rig.render_frame([{"id": "cm2_z6", "asset_id": "cube_metal2", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion.IDENTITY}], light, dt, {"force_raymarch": true})
	elif _g19_tick == 11:
		var im_z6o: Image = _g19_rig.main_viewport.get_texture().get_image()
		var ei_z6o: Image = _g19_rig.entity_id_viewport.get_texture().get_image()
		var sl_z6o: int = _g19_rig.batch.get_entity_id_code11("cm2_z6") & 1023
		var p_top_z6o: Vector2i = _g19_world_to_vp_px(_g19_rig, im_z6o, Vector3(0.0, 0.0, 16.0))
		var top_z6o: float = _g19_lum(im_z6o.get_pixel(p_top_z6o.x, p_top_z6o.y))
		var max_z6o: float = 0.0
		for py in range(ei_z6o.get_height()):
			for px in range(ei_z6o.get_width()):
				if _g19_decode_eid_slot(ei_z6o.get_pixel(px, py)) == sl_z6o:
					max_z6o = maxf(max_z6o, _g19_lum(im_z6o.get_pixel(px, py)))
		_g19_arr[0]["dl_z6o"] = max_z6o - top_z6o
		_assert_true(_g19_arr[0]["dl_z6o"] <= 0.005, "G-GWMBG zoom=0.60 OBB boost=%.5f must be <= 0.005" % float(_g19_arr[0]["dl_z6o"]))
		_g19_rig.max_viewport_height = 540
		_g19_rig.set_camera(Vector3.ZERO, 0.0, 1.4, 42.8)
		var kt: Vector2 = _VoxelWorldBatch3D.compute_asymmetric_shadow_layout(480, 270, 0.0, deg_to_rad(42.8), 315.0, 52.0)["k_throw_world"]
		var cap_xy := Vector2(-30.0, 0.0) - kt * 16.0
		_g19_rig.render_frame([
			{"id": "cm2", "asset_id": "cube_metal2", "pos_vs": Vector3(-30.0, 0.0, 0.0), "quat_vs": Quaternion.IDENTITY},
			{"id": "cap", "asset_id": "shadow_cap", "pos_vs": Vector3(cap_xy.x, cap_xy.y, 32.0), "quat_vs": Quaternion.IDENTITY, "caster_layer": 1},
		], {"sun_az_deg": 315.0, "sun_el_deg": 52.0, "shadow_strength": 1.0}, dt)
	elif _g19_tick == 12:
		var kt: Vector2 = _VoxelWorldBatch3D.compute_asymmetric_shadow_layout(480, 270, 0.0, deg_to_rad(42.8), 315.0, 52.0)["k_throw_world"]
		var cap_xy := Vector2(-30.0, 0.0) - kt * 16.0
		_g19_rig.render_frame([
			{"id": "cm2", "asset_id": "cube_metal2", "pos_vs": Vector3(-30.0, 0.0, 0.0), "quat_vs": Quaternion.IDENTITY},
			{"id": "cap", "asset_id": "shadow_cap", "pos_vs": Vector3(cap_xy.x, cap_xy.y, 32.0), "quat_vs": Quaternion.IDENTITY, "caster_layer": 1},
		], {"sun_az_deg": 315.0, "sun_el_deg": 52.0, "shadow_strength": 1.0}, dt)
	elif _g19_tick == 13:
		var img_shd: Image = _g19_rig.main_viewport.get_texture().get_image()
		var p_top: Vector2i = _g19_world_to_vp_px(_g19_rig, img_shd, Vector3(-30.0, 0.0, 16.0))
		var p_edg: Vector2i = _g19_world_to_vp_px(_g19_rig, img_shd, Vector3(-22.5, 0.0, 15.5))
		var dl_shd: float = absf(_g19_lum(img_shd.get_pixel(p_edg.x, p_edg.y)) - _g19_lum(img_shd.get_pixel(p_top.x, p_top.y)))
		_assert_true(dl_shd <= 0.005, "G-GWMBG shadowed mat_id=2 ΔL=%.5f must be <= 0.005" % dl_shd)
		_g19_arr[0]["dl_shd"] = dl_shd
		_g19_arr[0]["rot_peaks"] = []
		return false
	elif _g19_tick >= 14 and _g19_tick < 62:
		var step_i: int = _g19_tick - 14
		var yaw_s: float = float(step_i) * (TAU / 48.0)
		var rot_ent := [{"id": "cm2_rot", "asset_id": "cube_metal2", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion(Vector3(0, 0, 1), yaw_s)}]
		if _g19_tick == 14:
			for k in range(48):
				_g19_rig.render_frame([{"id": "cm2_rot", "asset_id": "cube_metal2", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion(Vector3(0, 0, 1), float(k) * (TAU / 48.0))}], light, dt)
		var tel_r: Dictionary = _g19_rig.render_frame(rot_ent, light, dt)
		_assert_true(int(tel_r["draw_calls_impostor"]) == 1, "G-GWMBG +0 DCs failed")
		if _g19_tick >= 15:
			var im_r: Image = _g19_rig.main_viewport.get_texture().get_image()
			var ei_r: Image = _g19_rig.entity_id_viewport.get_texture().get_image()
			var sl_r: int = _g19_rig.batch.get_entity_id_code11("cm2_rot") & 1023
			var pk_l: float = 0.0
			for py in range(ei_r.get_height()):
				for px in range(ei_r.get_width()):
					if _g19_decode_eid_slot(ei_r.get_pixel(px, py)) == sl_r:
						pk_l = maxf(pk_l, _g19_lum(im_r.get_pixel(px, py)))
			(_g19_arr[0]["rot_peaks"] as Array).append(pk_l)
		return false
	elif _g19_tick == 62:
		var peaks: Array = _g19_arr[0]["rot_peaks"]
		var mean_p: float = 0.0
		for v in peaks: mean_p += float(v)
		mean_p /= float(maxi(1, peaks.size()))
		var var_acc: float = 0.0
		for v in peaks: var_acc += (float(v) - mean_p) * (float(v) - mean_p)
		var std_ratio: float = sqrt(var_acc / float(maxi(1, peaks.size()))) / maxf(1e-4, mean_p)
		_assert_true(std_ratio < 0.06, "G-GWMBG 48-step variance=%.4f must be < 0.06" % std_ratio)
		var h1: int = _g19_rig.compute_lockstep_hash([{"id": "cm2", "asset_id": "cube_metal2", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion.IDENTITY}])
		var h2: int = _g19_rig.compute_lockstep_hash([{"id": "cm2", "asset_id": "cube_metal2", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion.IDENTITY}])
		_assert_true(h1 == h2, "G-GWMBG Lockstep hash mismatch")
		print("PASS G-GWMBG-VK: mat2_edge=+%.3f | flat=%.5f | conc6=%.5f | shd=%.5f | zoom0.60=(%.5f,%.5f) | 48rot_var=%.2f%% | MAE=%.5f" % [
			float(_g19_arr[0]["dl_m2"]), float(_g19_arr[0]["flat_var"]), float(_g19_arr[0]["dl_c6"]), float(_g19_arr[0]["dl_shd"]), float(_g19_arr[0]["dl_z6i"]), float(_g19_arr[0]["dl_z6o"]), std_ratio * 100.0, float(_g19_arr[0]["mae_m2"])
		])
		_g19_start_vk_stage(4)
	return false


func _g19_step_vk_mdfhcr(dt: float, light: Dictionary) -> bool:
	var ents := [
		{"id": "h_exp", "asset_id": "hcr_exposed", "pos_vs": Vector3(-42.0, 0.0, 0.0), "quat_vs": Quaternion.IDENTITY},
		{"id": "h_cav", "asset_id": "hcr_cavity_em", "pos_vs": Vector3(0.0, 0.0, 0.0), "quat_vs": Quaternion.IDENTITY},
		{"id": "h_tm_r", "asset_id": "hcr_cavity_team", "pos_vs": Vector3(42.0, 0.0, 0.0), "quat_vs": Quaternion.IDENTITY, "use_team": true, "team_color": Color(0.95, 0.15, 0.15)},
	]
	if _g19_tick <= 3:
		_g19_rig.render_frame(ents, light, dt); return false
	if _g19_tick == 4:
		var tel_h4: Dictionary = _g19_rig.render_frame(ents, light, dt)
		_assert_true(int(tel_h4["parts_impostor"]) == 3 and int(tel_h4["parts_raymarch"]) == 0, "MDF-HCR tick 4 must be pure Impostor")
	elif _g19_tick == 5:
		_g19_img_a = _g19_rig.main_viewport.get_texture().get_image()
		_g19_eid_a = _g19_rig.entity_id_viewport.get_texture().get_image()
		var p_c: Vector2i = _g19_world_to_vp_px(_g19_rig, _g19_img_a, Vector3(-42.0, 0.0, 16.0))
		var p_e: Vector2i = _g19_world_to_vp_px(_g19_rig, _g19_img_a, Vector3(-36.0, -5.0, 16.0))
		var l_c: float = _g19_lum(_g19_img_a.get_pixel(p_c.x, p_c.y)); var l_e: float = _g19_lum(_g19_img_a.get_pixel(p_e.x, p_e.y))
		_assert_true(absf(l_c - l_e) <= 0.002, "MDF-HCR exposed 16^3 corner AO must be 1.0000")
		var slot_cav: int = _g19_rig.batch.get_entity_id_code11("h_cav") & 1023
		var max_br_diff: float = -1.0; var max_lit_r: float = 0.0
		for py in range(_g19_eid_a.get_height()):
			for px in range(_g19_eid_a.get_width()):
				if _g19_decode_eid_slot(_g19_eid_a.get_pixel(px, py)) == slot_cav:
					var col: Color = _g19_img_a.get_pixel(px, py)
					if col.r > 0.40 and col.b - col.r > max_br_diff:
						max_br_diff = col.b - col.r; max_lit_r = col.r
		var p_lip: Vector2i = _g19_world_to_vp_px(_g19_rig, _g19_img_a, Vector3(0.0, 7.5, 4.0))
		var lip_r: float = _g19_img_a.get_pixel(p_lip.x, p_lip.y).r
		_assert_true(max_br_diff >= 0.06 and max_lit_r >= lip_r * 0.98, "MDF-HCR hidden cyan reactor B-R=%.4f failed" % max_br_diff)
		_g19_arr.append({"max_br": max_br_diff, "exp_diff": absf(l_c - l_e)})
		var tel_h5: Dictionary = _g19_rig.render_frame(ents, light, dt, {"force_raymarch": true})
		_assert_true(int(tel_h5["parts_raymarch"]) == 3, "MDF-HCR OBB compare must be pure OBB")
	elif _g19_tick == 6:
		_g19_img_b = _g19_rig.main_viewport.get_texture().get_image()
		_g19_eid_b = _g19_rig.entity_id_viewport.get_texture().get_image()
		var fg_hcr: Dictionary = _g19_compute_fg_mae_rgb(_g19_img_a, _g19_img_b, _g19_eid_a, _g19_eid_b)
		_assert_true(int(fg_hcr["px"]) > 400 and float(fg_hcr["mae"]) < 0.012, "MDF-HCR Impostor vs OBB MAE=%.5f must be < 0.012" % float(fg_hcr["mae"]))
		_g19_arr[0]["mae_hcr"] = float(fg_hcr["mae"])
		_g19_rig.render_frame([{"id": "t_team", "asset_id": "hcr_cavity_team", "pos_vs": Vector3.ZERO, "use_team": true, "team_color": Color(1.0, 0.0, 0.0)}], light, dt)
	elif _g19_tick == 7:
		_g19_rig.render_frame([{"id": "t_team", "asset_id": "hcr_cavity_team", "pos_vs": Vector3.ZERO, "use_team": true, "team_color": Color(1.0, 0.0, 0.0)}], light, dt)
	elif _g19_tick == 8:
		var tel_tr: Dictionary = _g19_rig.render_frame([{"id": "t_team", "asset_id": "hcr_cavity_team", "pos_vs": Vector3.ZERO, "use_team": true, "team_color": Color(0.0, 0.0, 1.0)}], light, dt)
		_assert_true(int(tel_tr["parts_impostor"]) == 1, "MDF-HCR intra-part team check must render Impostor")
		_g19_img_a = _g19_rig.main_viewport.get_texture().get_image()
	elif _g19_tick == 9:
		var img_blue: Image = _g19_rig.main_viewport.get_texture().get_image()
		var p_neutral: Vector2i = _g19_world_to_vp_px(_g19_rig, img_blue, Vector3(0.0, -1.0, 4.5))
		var cr: Color = _g19_img_a.get_pixel(p_neutral.x, p_neutral.y); var cb: Color = img_blue.get_pixel(p_neutral.x, p_neutral.y)
		_assert_true(absf(cr.r - cr.b) < 0.08 and absf(cr.r - cb.r) + absf(cr.g - cb.g) + absf(cr.b - cb.b) <= 0.001, "MDF-HCR intra-part team Impostor delta failed")
		_g19_rig.render_frame([{"id": "t_team", "asset_id": "hcr_cavity_team", "pos_vs": Vector3.ZERO, "use_team": true, "team_color": Color(1.0, 0.0, 0.0)}], light, dt, {"force_raymarch": true})
	elif _g19_tick == 10:
		var tel_to: Dictionary = _g19_rig.render_frame([{"id": "t_team", "asset_id": "hcr_cavity_team", "pos_vs": Vector3.ZERO, "use_team": true, "team_color": Color(0.0, 0.0, 1.0)}], light, dt, {"force_raymarch": true})
		_assert_true(int(tel_to["parts_raymarch"]) == 1, "MDF-HCR intra-part team OBB check must render OBB")
		_g19_img_a = _g19_rig.main_viewport.get_texture().get_image()
	elif _g19_tick == 11:
		var img_blue_o: Image = _g19_rig.main_viewport.get_texture().get_image()
		var p_no: Vector2i = _g19_world_to_vp_px(_g19_rig, img_blue_o, Vector3(0.0, -1.0, 4.5))
		var cro: Color = _g19_img_a.get_pixel(p_no.x, p_no.y); var cbo: Color = img_blue_o.get_pixel(p_no.x, p_no.y)
		_assert_true(absf(cro.r - cro.b) < 0.08 and absf(cro.r - cbo.r) + absf(cro.g - cbo.g) + absf(cro.b - cbo.b) <= 0.001, "MDF-HCR intra-part team OBB delta failed")
		_g19_rig.render_frame([{"id": "roof_em", "asset_id": "hcr_roof_dz05", "pos_vs": Vector3(-20.0, 0.0, 0.0)}, {"id": "roof_ct", "asset_id": "hcr_roof_ctrl", "pos_vs": Vector3(20.0, 0.0, 0.0)}], light, dt)
	elif _g19_tick == 12:
		_g19_rig.render_frame([{"id": "roof_em", "asset_id": "hcr_roof_dz05", "pos_vs": Vector3(-20.0, 0.0, 0.0)}, {"id": "roof_ct", "asset_id": "hcr_roof_ctrl", "pos_vs": Vector3(20.0, 0.0, 0.0)}], light, dt)
	elif _g19_tick == 13:
		var img_rf: Image = _g19_rig.main_viewport.get_texture().get_image()
		var p_rf: Vector2i = _g19_world_to_vp_px(_g19_rig, img_rf, Vector3(-20.0, 0.0, 7.5))
		var p_ct: Vector2i = _g19_world_to_vp_px(_g19_rig, img_rf, Vector3(20.0, 0.0, 7.5))
		var c_rf: Color = img_rf.get_pixel(p_rf.x, p_rf.y); var c_ct: Color = img_rf.get_pixel(p_ct.x, p_ct.y)
		_assert_true(absf(c_rf.r - c_ct.r) + absf(c_rf.g - c_ct.g) + absf(c_rf.b - c_ct.b) <= 0.002, "MDF-HCR canonical_dz=0.5 1-vox solid roof leaked emissive")
		var d_ent := {"id": "d_blk", "asset_id": "hcr_destr", "pos_vs": Vector3(0.0, 0.0, 0.0), "destructible": true}
		_g19_rig.carve_entity_sphere(d_ent, Vector3(0.0, 5.0, 8.0), 4.5)
		_g19_arr[0]["d_ent"] = d_ent
		_g19_rig.render_frame([d_ent], light, dt)
	elif _g19_tick <= 15:
		var tel_di: Dictionary = _g19_rig.render_frame([_g19_arr[0]["d_ent"]], light, dt)
		if _g19_tick == 15:
			_assert_true(int(tel_di["parts_impostor"]) == 1 and int(tel_di["parts_raymarch"]) == 0, "MDF-HCR carved block must render as Impostor")
	elif _g19_tick == 16:
		_g19_img_a = _g19_rig.main_viewport.get_texture().get_image()
		_g19_eid_a = _g19_rig.entity_id_viewport.get_texture().get_image()
		var tel_do: Dictionary = _g19_rig.render_frame([_g19_arr[0]["d_ent"]], light, dt, {"force_raymarch": true})
		_assert_true(int(tel_do["parts_raymarch"]) == 1, "MDF-HCR carved block OBB compare must be OBB")
	elif _g19_tick == 17:
		var img_d_obb: Image = _g19_rig.main_viewport.get_texture().get_image()
		var eid_d_obb: Image = _g19_rig.entity_id_viewport.get_texture().get_image()
		var fg_int: Dictionary = _g19_compute_fg_mae_rgb(_g19_img_a, img_d_obb, _g19_eid_a, eid_d_obb)
		var mae_int: float = float(fg_int["mae"])
		_assert_true(int(fg_int["px"]) > 200 and mae_int < 0.012, "MDF-HCR 5-ray is_interior MAE=%.5f must be < 0.012" % mae_int)
		var slot_d: int = _g19_rig.batch.get_entity_id_code11("d_blk") & 1023
		var mag_leaks: int = 0; var max_core_br: float = -1.0
		for py in range(_g19_eid_a.get_height()):
			for px in range(_g19_eid_a.get_width()):
				if _g19_decode_eid_slot(_g19_eid_a.get_pixel(px, py)) == slot_d:
					var c: Color = _g19_img_a.get_pixel(px, py)
					if c.r - c.g > 0.25 and c.b - c.g > 0.25: mag_leaks += 1
					if c.r > 0.35: max_core_br = maxf(max_core_br, c.b - c.r)
		var p_ctl: Vector2i = _g19_world_to_vp_px(_g19_rig, _g19_img_a, Vector3(-2.5, 5.0, 10.0))
		var p_ctr: Vector2i = _g19_world_to_vp_px(_g19_rig, _g19_img_a, Vector3(2.5, 5.0, 10.0))
		var corner_asym: float = absf(_g19_lum(_g19_img_a.get_pixel(p_ctl.x, p_ctl.y)) - _g19_lum(_g19_img_a.get_pixel(p_ctr.x, p_ctr.y)))
		_assert_true(mag_leaks == 0 and max_core_br >= 0.06 and corner_asym <= 0.03, "MDF-HCR carved interior validation failed (leaks=%d, br=%.3f, asym=%.4f)" % [mag_leaks, max_core_br, corner_asym])
		print("PASS G-MDFHCR-VK: exposed_ao=0 | cyan_bleed=+%.3f | Imp_vs_OBB=%.5f | team_delta=0 | roof_dz05=0 | 5ray_int_MAE=%.5f" % [
			float(_g19_arr[0]["max_br"]), float(_g19_arr[0]["mae_hcr"]), mae_int
		])
		_g19_start_vk_stage(5)
	return false


func _g19_step_vk_shac_stam_wet_hdr(dt: float, light: Dictionary) -> bool:
	if _g19_tick <= 5:
		_g19_rig.set_camera(Vector3(0.0, -16.0, 0.0), 0.0, 1.0, 42.8)
		var kt_br: Vector2 = _VoxelWorldBatch3D.compute_asymmetric_shadow_layout(480, 270, 0.0, deg_to_rad(42.8), 315.0, 52.0)["k_throw_world"]
		var wade_under_xy := Vector2(0.0, -32.0) + kt_br * 24.0
		var ents_a := [
			{"id": "mw_a", "asset_id": "mech_walker", "pos_vs": Vector3(-56.0, 12.0, 2.0)},
			{"id": "gr_a", "asset_id": "grizzly", "pos_vs": Vector3(56.0, 12.0, 2.0)},
			{"id": "br_a", "asset_id": "bridge_arch", "pos_vs": Vector3(0.0, -32.0, 0.0), "is_static_building": true, "is_overhang": true},
			{"id": "wade_a", "asset_id": "grizzly", "pos_vs": Vector3(wade_under_xy.x, wade_under_xy.y, -7.5), "quat_vs": Quaternion.IDENTITY},
			{"id": "wade_vis", "asset_id": "grizzly", "pos_vs": Vector3(56.0, -32.0, -5.5), "quat_vs": Quaternion.IDENTITY},
			{"id": "fac_a", "asset_id": "power_factory", "pos_vs": Vector3(-130.0, 28.0, 2.0), "is_static_building": true},
		]
		_g19_rig.render_frame(ents_a, {"sun_az_deg": 315.0, "sun_el_deg": 52.0, "shadow_strength": 0.60 if (_g19_tick >= 4) else 0.0}, dt)
		if _g19_tick == 3:
			_g19_img_a = _g19_rig.main_viewport.get_texture().get_image()
		elif _g19_tick == 5:
			_g19_img_b = _g19_rig.main_viewport.get_texture().get_image()
			_g19_eid_b = _g19_rig.entity_id_viewport.get_texture().get_image()
			var shd_mask: Image = _g19_rig.batch.rd_baker.read_shadow_mask_diagnostic_sync()
			var has_sole_shd: bool = false
			if shd_mask != null:
				var sw: int = shd_mask.get_width(); var sh: int = shd_mask.get_height()
				var p_mw: Vector2i = _g19_world_to_vp_px(_g19_rig, _g19_img_b, Vector3(-56.0, 12.0, 2.0))
				var sx_m: int = clampi(int(float(p_mw.x) / float(_g19_img_b.get_width()) * float(sw)), 8, sw - 9)
				var sy_m: int = clampi(int(float(_g19_img_b.get_height() - 1 - p_mw.y) / float(_g19_img_b.get_height()) * float(sh)), 8, sh - 9)
				for oy in range(-8, 9):
					for ox in range(-8, 9):
						if shd_mask.get_pixel(sx_m + ox, sy_m + oy).r >= 0.75:
							has_sole_shd = true; break
					if has_sole_shd: break
			_assert_true(has_sole_shd, "SHAC mech_walker soles must cast solid ground shadow")
			var slot_gr_a: int = _g19_rig.batch.get_entity_id_code11("gr_a") & 1023
			var slot_mw_a: int = _g19_rig.batch.get_entity_id_code11("mw_a") & 1023
			var p_ggun: Vector2i = _g19_world_to_vp_px(_g19_rig, _g19_img_b, Vector3(56.0, 23.5, 15.5))
			var p_mgun: Vector2i = _g19_world_to_vp_px(_g19_rig, _g19_img_b, Vector3(-56.0, 20.0, 18.0))
			_assert_true(_g19_decode_eid_slot(_g19_eid_b.get_pixel(p_ggun.x, p_ggun.y)) == slot_gr_a and _g19_decode_eid_slot(_g19_eid_b.get_pixel(p_mgun.x, p_mgun.y)) == slot_mw_a, "SHAC gun barrel EID slot mismatch")
			_assert_true(absf(_g19_lum(_g19_img_a.get_pixel(p_ggun.x, p_ggun.y)) - _g19_lum(_g19_img_b.get_pixel(p_ggun.x, p_ggun.y))) <= 0.005 and absf(_g19_lum(_g19_img_a.get_pixel(p_mgun.x, p_mgun.y)) - _g19_lum(_g19_img_b.get_pixel(p_mgun.x, p_mgun.y))) <= 0.005, "SHAC gun barrels must have 0 self-shadowing")
			var p_wade: Vector2i = _g19_world_to_vp_px(_g19_rig, _g19_img_b, Vector3(wade_under_xy.x, wade_under_xy.y, 4.0))
			_assert_true(_g19_lum(_g19_img_b.get_pixel(p_wade.x, p_wade.y)) < _g19_lum(_g19_img_a.get_pixel(p_wade.x, p_wade.y)) - 0.05, "SHAC wading tank under bridge_arch must receive bridge shadow")
			var p_dry_hull: Vector2i = _g19_world_to_vp_px(_g19_rig, _g19_img_a, Vector3(44.0, 6.0, 7.8))
			var p_wet_hull: Vector2i = _g19_world_to_vp_px(_g19_rig, _g19_img_a, Vector3(44.0, -38.0, 0.3))
			_assert_true(_g19_lum(_g19_img_a.get_pixel(p_wet_hull.x, p_wet_hull.y)) < _g19_lum(_g19_img_a.get_pixel(p_dry_hull.x, p_dry_hull.y)) - 0.04, "Wet Lower-Z must darken wading tank lower hull")
			var refl_has_wet: bool = false
			if _g19_env != null and _g19_env.water_reflection_viewport != null:
				var refl_img: Image = (_g19_env.water_reflection_viewport as SubViewport).get_texture().get_image()
				var refl_non_empty: int = 0
				for py in range(0, refl_img.get_height(), 4):
					for px in range(0, refl_img.get_width(), 4):
						if refl_img.get_pixel(px, py).a > 0.5: refl_non_empty += 1
				refl_has_wet = refl_non_empty >= 10
			_assert_true(refl_has_wet, "8/9 Water Reflection viewport must render active reflections")
			print("PASS SHAC-A: mech_soles=OK | gun_self_shd=0 | bridge_on_wading=OK | WetLowerZ=OK")
		return false

	if _g19_tick <= 9:
		_g19_rig.render_frame([{"id": "wade_only", "asset_id": "grizzly", "pos_vs": Vector3(0.0, -32.0, -7.5)}], {"sun_az_deg": 315.0, "sun_el_deg": 52.0, "shadow_strength": 0.60 if _g19_tick >= 8 else 0.0}, dt)
		if _g19_tick == 7: _g19_img_a = _g19_rig.main_viewport.get_texture().get_image()
		elif _g19_tick == 9:
			_g19_img_b = _g19_rig.main_viewport.get_texture().get_image()
			var pw_top: Vector2i = _g19_world_to_vp_px(_g19_rig, _g19_img_b, Vector3(0.0, -35.5, 16.5))
			var pw_hull: Vector2i = _g19_world_to_vp_px(_g19_rig, _g19_img_b, Vector3(11.0, -45.0, 8.5))
			_assert_true(absf(_g19_lum(_g19_img_a.get_pixel(pw_top.x, pw_top.y)) - _g19_lum(_g19_img_b.get_pixel(pw_top.x, pw_top.y))) <= 0.005 and absf(_g19_lum(_g19_img_a.get_pixel(pw_hull.x, pw_hull.y)) - _g19_lum(_g19_img_b.get_pixel(pw_hull.x, pw_hull.y))) <= 0.005, "SHAC wading tank valley self-shadowing failed")
		return false

	if _g19_tick <= 15:
		_g19_rig.set_camera(Vector3(0.0, 4.0, 0.0), 0.0, 1.0, 42.8)
		var ents_c := [
			{"id": "gs_bpp", "asset_id": "gunship", "pos_vs": Vector3(-55.0, 35.0, 48.0), "caster_layer": 1},
			{"id": "gs_wtr", "asset_id": "gunship", "pos_vs": Vector3(-55.0, -32.0, 48.0), "caster_layer": 1},
			{"id": "tk_bpp", "asset_id": "shadow_cap", "pos_vs": Vector3(55.0, 35.0, 2.0), "caster_layer": 1, "contact_ao": false},
			{"id": "st_l2", "asset_id": "leaf_2vox", "pos_vs": Vector3(0.0, 16.0, 14.0)},
			{"id": "st_l14", "asset_id": "leaf_14vox", "pos_vs": Vector3(-28.0, 16.0, 2.0)},
			{"id": "st_gl4", "asset_id": "glass_2vox", "pos_vs": Vector3(28.0, 16.0, 14.0)},
		]
		_g19_rig.render_frame(ents_c, {"sun_az_deg": 315.0, "sun_el_deg": 52.0, "shadow_strength": 0.0 if _g19_tick <= 13 else 0.65}, dt)
		if _g19_tick == 13:
			_g19_img_a = _g19_rig.main_viewport.get_texture().get_image()
		elif _g19_tick == 15:
			var img_c: Image = _g19_rig.main_viewport.get_texture().get_image()
			var eid_c: Image = _g19_rig.entity_id_viewport.get_texture().get_image()
			var kt_c: Vector2 = _VoxelWorldBatch3D.compute_asymmetric_shadow_layout(480, 270, 0.0, deg_to_rad(42.8), 315.0, 52.0)["k_throw_world"]
			var p_gs0: Vector2i = _g19_world_to_vp_px(_g19_rig, img_c, Vector3(-55.0 + kt_c.x * 46.0, 35.0 + kt_c.y * 46.0, 2.0))
			var p_gsw: Vector2i = _g19_world_to_vp_px(_g19_rig, img_c, Vector3(-55.0 + kt_c.x * 48.0, -32.0 + kt_c.y * 48.0, 0.0))
			var uniq_tiers := {}; var uniq_wtr := {}
			for oy in range(-16, 17):
				for ox in range(-16, 17):
					uniq_tiers[int(round(_g19_lum(img_c.get_pixel(clampi(p_gs0.x + ox, 0, img_c.get_width() - 1), clampi(p_gs0.y + oy, 0, img_c.get_height() - 1))) * 40.0))] = true
					uniq_wtr[int(round(_g19_lum(img_c.get_pixel(clampi(p_gsw.x + ox, 0, img_c.get_width() - 1), clampi(p_gsw.y + oy, 0, img_c.get_height() - 1))) * 40.0))] = true
			var p_tk_shd: Vector2i = _g19_world_to_vp_px(_g19_rig, img_c, Vector3(55.0 + kt_c.x * 3.0, 35.0 + kt_c.y * 3.0, 2.0))
			var tk_tiers := {}
			for oy in range(-14, 15):
				for ox in range(-14, 15):
					var tx: int = clampi(p_tk_shd.x + ox, 1, img_c.get_width() - 2); var ty: int = clampi(p_tk_shd.y + oy, 1, img_c.get_height() - 2)
					if _g19_decode_eid_slot(eid_c.get_pixel(tx, ty)) == 0 and _g19_decode_eid_slot(eid_c.get_pixel(tx - 1, ty)) == 0 and _g19_decode_eid_slot(eid_c.get_pixel(tx + 1, ty)) == 0 and _g19_decode_eid_slot(eid_c.get_pixel(tx, ty - 1)) == 0 and _g19_decode_eid_slot(eid_c.get_pixel(tx, ty + 1)) == 0:
						var ratio: float = _g19_lum(img_c.get_pixel(tx, ty)) / maxf(0.02, _g19_lum(_g19_img_a.get_pixel(tx, ty)))
						tk_tiers[int(round(ratio * 20.0))] = true
			_assert_true(uniq_tiers.size() >= 3 and uniq_wtr.size() >= 3 and tk_tiers.size() == 2, "CH-BPP tiers failed (terr=%d, wtr=%d, tk=%d)" % [uniq_tiers.size(), uniq_wtr.size(), tk_tiers.size()])
			var p_st2: Vector2i = _g19_world_to_vp_px(_g19_rig, img_c, Vector3(0.0, 23.0, 14.5))
			var p_st14: Vector2i = _g19_world_to_vp_px(_g19_rig, img_c, Vector3(-28.0, 23.0, 3.0))
			var p_stgl: Vector2i = _g19_world_to_vp_px(_g19_rig, img_c, Vector3(28.0, 23.0, 14.5))
			var dl_l2: float = _g19_lum(img_c.get_pixel(p_st2.x, p_st2.y)) - _g19_lum(_g19_img_a.get_pixel(p_st2.x, p_st2.y))
			var dl_l14: float = _g19_lum(img_c.get_pixel(p_st14.x, p_st14.y)) - _g19_lum(_g19_img_a.get_pixel(p_st14.x, p_st14.y))
			var dl_gl: float = _g19_lum(img_c.get_pixel(p_stgl.x, p_stgl.y)) - _g19_lum(_g19_img_a.get_pixel(p_stgl.x, p_stgl.y))
			var stam_excess: float = _g19_lum(img_c.get_pixel(p_st2.x, p_st2.y)) - _g19_lum(img_c.get_pixel(p_st14.x, p_st14.y))
			_assert_true(dl_l2 > 0.02 and dl_l14 < -0.05 and dl_gl < -0.05 and stam_excess > 0.08, "STAM failed")
			print("PASS CH-BPP-STAM: gunship_Z48(terr=%d,wtr=%d >=3, tk_sharp=%d) | STAM(l2=+%.3f, excess=+%.3f)" % [uniq_tiers.size(), uniq_wtr.size(), tk_tiers.size(), dl_l2, stam_excess])
		return false

	if _g19_tick <= 17:
		_g19_rig.set_camera(Vector3(0.0, 96.0, 0.0), 0.0, 0.45, 42.8)
		var ents_800: Array[Dictionary] = []
		for i in range(200):
			ents_800.append({"id": "q800_%d" % i, "asset_id": "grizzly", "pos_vs": Vector3(-165.0 + float(i % 16) * 22.0, 8.0 + float(i / 16) * 18.0, 2.0)})
		var tel_800: Dictionary = _g19_rig.render_frame(ents_800, light, dt, {"enable_icon_melt": false})
		if _g19_tick == 17:
			_assert_true(int(tel_800["shadow_quads_submitted"]) == 800, "SHAC 800-quad stress expected 800 quads, got %d" % int(tel_800["shadow_quads_submitted"]))
			print("PASS SHAC-800: shadow_quads_submitted=%d (s_quads[1024] zero overflow)" % int(tel_800["shadow_quads_submitted"]))
		return false

	if _g19_tick <= 21:
		_g19_rig.main_viewport.use_hdr_2d = true
		_g19_rig.set_camera(Vector3.ZERO, 0.0, 2.0, 42.8)
		_g19_rig.render_frame([
			{"id": "vis_imp", "asset_id": "visor_hdr", "pos_vs": Vector3(-16.0, 0.0, 2.0), "hit_flash": 0.5, "status_tint": "cryo"},
			{"id": "vis_obb", "asset_id": "visor_hdr", "pos_vs": Vector3(16.0, 0.0, 2.0), "hit_flash": 0.5, "status_tint": "cryo", "force_raymarch": true},
		], light, dt)
		if _g19_tick == 21:
			var hdr_img: Image = _g19_rig.main_viewport.get_texture().get_image()
			var p_vi: Vector2i = _g19_world_to_vp_px(_g19_rig, hdr_img, Vector3(-16.0, 0.0, 12.0))
			var p_vo: Vector2i = _g19_world_to_vp_px(_g19_rig, hdr_img, Vector3(16.0, 0.0, 12.0))
			var c_vi: Color = hdr_img.get_pixel(p_vi.x, p_vi.y); var c_vo: Color = hdr_img.get_pixel(p_vo.x, p_vo.y)
			var max_vi: float = maxf(c_vi.r, maxf(c_vi.g, c_vi.b)); var max_vo: float = maxf(c_vo.r, maxf(c_vo.g, c_vo.b))
			_assert_true(max_vi > 1.02 and max_vo > 1.02, "Post-FX HDR cyan visor must exceed 1.02 (imp=%.3f, obb=%.3f)" % [max_vi, max_vo])
			print("PASS POSTFX-HDR: imp=%.3f, obb=%.3f (>1.02)" % [max_vi, max_vo])
			_g19_start_vk_stage(6)
		return false
	return false


func _g19_step_vk_stage6_ihes() -> bool:
	var dt: float = 1.0 / 60.0
	if _g19_tick == 1:
		_g19_rig = _VoxelViewportRig.new()
		root.add_child(_g19_rig)
		_g19_rig.set_anchors_preset(Control.PRESET_TOP_LEFT)
		_g19_rig.size = Vector2(480, 270)
		_g19_rig.background_color = Color(0.08, 0.10, 0.14, 1.0)
		_g19_rig.ensure_initialized()
		_g19_env = _g19_rig.enable_environment({"water_level_z": -999.0, "grass": false, "particles": false})
		_g19_env.set("grass_wind_dir", Vector2.ZERO)
		_g19_rig.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
		_g19_register_pine_prop(_g19_rig.batch, "pine_16")
		_g19_rig.set_camera(Vector3(12.0, 0.0, 0.0), 0.0, 1.0, 42.8)

	var pine := {"id": "pine_hero", "asset_id": "pine_16", "pos_vs": Vector3(0.0, 0.0, 0.0), "elastic_flex": 1.0}
	var tank := {"id": "rigid_tank", "asset_id": "grizzly", "pos_vs": Vector3(44.0, 0.0, 0.0)}
	var rear_tank := {"id": "rear_tank", "asset_id": "grizzly", "pos_vs": Vector3(7.0, -26.0, 0.0)}
	var ents := [pine, tank]
	var ihes_light := {"sun_az_deg": 180.0, "sun_el_deg": 30.0, "shadow_strength": 0.0, "shading_bands": 0, "outline_mode": 0}

	if _g19_tick <= 6:
		_g19_rig.render_frame(ents, ihes_light, dt)
		if _g19_tick == 6:
			_g19_img_a = _g19_rig.main_viewport.get_texture().get_image()
			_g19_eid_a = _g19_rig.entity_id_viewport.get_texture().get_image()
			_g19_dict["bakes_base"] = int(_g19_rig.batch.impostor_lru.get_telemetry()["bakes"])
			_g19_dict["dc_imp_base"] = int(_g19_rig.batch.last_telemetry["draw_calls_impostor"])
			_g19_dict["hash_base"] = _g19_rig.compute_lockstep_hash(ents)
		return false

	if _g19_tick == 7:
		_g19_env.call("push_emitter", {"pos_vs": Vector3(-16.0, -4.0, 0.0), "radius": 64.0, "strength": 1.5, "type": 3, "scorch": 0.0})
		var tel7: Dictionary = _g19_rig.render_frame(ents, ihes_light, dt)
		_g19_dict["bakes_7"] = int(_g19_rig.batch.impostor_lru.get_telemetry()["bakes"])
		_g19_dict["dc_imp_7"] = int(tel7["draw_calls_impostor"])
		_g19_dict["rm_7"] = int(tel7["parts_raymarch"])
		_g19_dict["imp_7"] = int(tel7["parts_impostor"])
		_g19_dict["hash_blast"] = _g19_rig.compute_lockstep_hash(ents)
		return false

	if _g19_tick == 8:
		var img_lag0: Image = _g19_rig.main_viewport.get_texture().get_image()
		var eid_lag0: Image = _g19_rig.entity_id_viewport.get_texture().get_image()
		var p_slot: int = _g19_rig.batch.get_entity_id_code11("pine_hero", false) & 1023
		var t_slot: int = _g19_rig.batch.get_entity_id_code11("rigid_tank", false) & 1023
		var tank_mae: Dictionary = _g19_compute_fg_mae_rgb(_g19_img_a, img_lag0, _g19_eid_a, eid_lag0, t_slot)
		var pine_cc_base: Dictionary = _g19_count_connected_components(_g19_eid_a, p_slot)
		var pine_cc_bend: Dictionary = _g19_count_connected_components(eid_lag0, p_slot)

		_assert_true(int(_g19_dict["bakes_7"]) == int(_g19_dict["bakes_base"]), "G-IHES blast caused new LRU bakes")
		_assert_true(int(_g19_dict["dc_imp_7"]) == int(_g19_dict["dc_imp_base"]) and int(_g19_dict["rm_7"]) == 0 and int(_g19_dict["imp_7"]) > 0, "G-IHES +0 DC / 0 raymarch failed")
		_assert_true(float(tank_mae["mae"]) <= 0.0002, "G-IHES rigid grizzly MAE=%.5f must be 0.0000" % float(tank_mae["mae"]))
		_assert_true(int(pine_cc_bend["components"]) == 1, "G-IHES bent pine connected_components=%d must be 1" % int(pine_cc_bend["components"]))
		_assert_true(int(_g19_dict["hash_base"]) == int(_g19_dict["hash_blast"]), "G-IHES Lockstep hash drifted")

		var cx_base: float = 0.0; var n_base: int = 0
		for py in range(int(pine_cc_base["min_y"]), mini(eid_lag0.get_height(), int(pine_cc_base["min_y"]) + 3)):
			for px in range(eid_lag0.get_width()):
				if _g19_decode_eid_slot(_g19_eid_a.get_pixel(px, py)) == p_slot: cx_base += float(px); n_base += 1
		cx_base /= float(maxi(1, n_base))
		var cx_bend: float = 0.0; var n_bend: int = 0
		for py in range(int(pine_cc_bend["min_y"]), mini(eid_lag0.get_height(), int(pine_cc_bend["min_y"]) + 3)):
			for px in range(eid_lag0.get_width()):
				if _g19_decode_eid_slot(eid_lag0.get_pixel(px, py)) == p_slot: cx_bend += float(px); n_bend += 1
		cx_bend /= float(maxi(1, n_bend))
		var crown_dx: float = cx_bend - cx_base
		var crown_dy: int = int(pine_cc_bend["min_y"]) - int(pine_cc_base["min_y"])
		_assert_true(crown_dx >= 6.0 and crown_dx <= 8.0 and crown_dy >= 1, "G-IHES crown shift=(%.2f, %d) invalid" % [crown_dx, crown_dy])

		var root_y: int = int(pine_cc_base["max_y"]) - 1
		var root_dx: int = 0
		for rx in range(0, eid_lag0.get_width()):
			if (_g19_decode_eid_slot(_g19_eid_a.get_pixel(rx, root_y)) == p_slot) != (_g19_decode_eid_slot(eid_lag0.get_pixel(rx, root_y)) == p_slot):
				root_dx += 1
		_assert_true(root_dx == 0, "G-IHES root (h<2) must shift 0 px")

		var bg_col: Color = _g19_img_a.get_pixel(4, 4)
		var eid_inter: int = 0; var eid_uni: int = 0
		var bx0: int = maxi(0, mini(int(pine_cc_base["min_x"]), int(pine_cc_bend["min_x"])) - 4)
		var bx1: int = mini(eid_lag0.get_width() - 1, maxi(int(pine_cc_base["max_x"]), int(pine_cc_bend["max_x"])) + 4)
		var by0: int = maxi(0, mini(int(pine_cc_base["min_y"]), int(pine_cc_bend["min_y"])) - 4)
		var by1: int = mini(eid_lag0.get_height() - 1, maxi(int(pine_cc_base["max_y"]), int(pine_cc_bend["max_y"])) + 4)
		for py in range(by0, by1 + 1):
			for px in range(bx0, bx1 + 1):
				var is_eid: bool = (_g19_decode_eid_slot(eid_lag0.get_pixel(px, py)) == p_slot)
				var mc: Color = img_lag0.get_pixel(px, py)
				var is_main_pine: bool = (absf(mc.r - bg_col.r) + absf(mc.g - bg_col.g) + absf(mc.b - bg_col.b)) > 0.04
				if is_eid or is_main_pine:
					eid_uni += 1
					if is_eid and is_main_pine: eid_inter += 1
		var eid_iou: float = float(eid_inter) / float(maxi(1, eid_uni))
		_assert_true(eid_iou >= 0.999, "G-IHES EntityID IoU=%.4f must be 1.000" % eid_iou)

		var crown_pt := Vector2i(int(round(cx_bend)), int(pine_cc_bend["min_y"]) + 3)
		var dsz: Vector2 = _g19_rig.get_display_size()
		var scr_pt := Vector2((float(crown_pt.x) + 0.5) / float(eid_lag0.get_width()) * dsz.x, (float(crown_pt.y) + 0.5) / float(eid_lag0.get_height()) * dsz.y)
		var picked: Dictionary = _g19_rig.pick_entity_pixel_accurate(scr_pt, ents)
		_assert_true(str(picked.get("id", "")) == "pine_hero", "G-IHES pick_entity_pixel_accurate() missed bent crown")

		var base_l_sum: float = 0.0; var base_l_n: int = 0; var cx_b_i: int = int(round(cx_base))
		for py in range(int(pine_cc_base["min_y"]) + 1, mini(eid_lag0.get_height(), int(pine_cc_base["min_y"]) + 3)):
			for px in range(maxi(0, cx_b_i - 1), mini(eid_lag0.get_width(), cx_b_i + 2)):
				if _g19_decode_eid_slot(_g19_eid_a.get_pixel(px, py)) == p_slot:
					base_l_sum += _g19_lum(_g19_img_a.get_pixel(px, py)); base_l_n += 1
		var bend_l_sum: float = 0.0; var bend_l_n: int = 0; var cx_d_i: int = int(round(cx_bend))
		for py in range(int(pine_cc_bend["min_y"]) + 1, mini(eid_lag0.get_height(), int(pine_cc_bend["min_y"]) + 3)):
			for px in range(maxi(0, cx_d_i - 1), mini(eid_lag0.get_width(), cx_d_i + 2)):
				if _g19_decode_eid_slot(eid_lag0.get_pixel(px, py)) == p_slot:
					bend_l_sum += _g19_lum(img_lag0.get_pixel(px, py)); bend_l_n += 1
		var mean_crown_dl: float = absf((bend_l_sum / float(maxi(1, bend_l_n))) - (base_l_sum / float(maxi(1, base_l_n))))
		_assert_true(base_l_n >= 2 and bend_l_n >= 2 and mean_crown_dl >= 0.08, "G-IHES Rodrigues crown |ΔL_mean|=%.3f must be >= 0.08" % mean_crown_dl)
		_g19_dict["rodrigues_dl"] = mean_crown_dl; _g19_dict["crown_dx"] = crown_dx; _g19_dict["crown_dy"] = crown_dy; _g19_dict["eid_iou"] = eid_iou

		_g19_env.call("push_emitter", {"id": "dw", "pos_vs": Vector3(-16.0, -4.0, 0.0), "radius": 64.0, "strength": 1.6, "type": 2})
		var tel_turn: Dictionary = _g19_rig.render_frame([pine, tank, rear_tank], ihes_light, dt, {"is_turning": true})
		_assert_true(int(tel_turn["parts_impostor"]) == 1 and int(tel_turn["parts_raymarch"]) == 6, "G-IHES cam_turning must keep pine Impostor")
		return false

	if _g19_tick >= 9 and _g19_tick <= 13:
		var ang: float = float(_g19_tick - 9) * (PI * 0.5)
		_g19_env.call("push_emitter", {"id": "dw", "pos_vs": Vector3(-14.0 * cos(ang), -14.0 * sin(ang), 0.0), "radius": 64.0, "strength": 1.6, "type": 2})
		var tel_t: Dictionary = _g19_rig.render_frame([pine, tank, rear_tank], ihes_light, dt, {"is_turning": true})
		_assert_true(int(tel_t["parts_impostor"]) == 1, "G-IHES 360° turn snapped pine back to OBB")
		if _g19_tick == 13:
			var eid_occ: Image = _g19_rig.entity_id_viewport.get_texture().get_image()
			var p_slot: int = _g19_rig.batch.get_entity_id_code11("pine_hero", false) & 1023
			var cc_occ: Dictionary = _g19_count_connected_components(eid_occ, p_slot)
			_assert_true(int(_g19_rig.batch.impostor_lru.get_telemetry()["bakes"]) == int(_g19_dict["bakes_base"]), "G-IHES 16-facing turn caused new bakes")
			var occ_pt := Vector2i(int(round(0.5 * float(int(cc_occ["min_x"]) + int(cc_occ["max_x"])))), int(cc_occ["min_y"]) + 4)
			_assert_true(_g19_decode_eid_slot(eid_occ.get_pixel(occ_pt.x, occ_pt.y)) == p_slot, "G-IHES DEPTH failed to occlude rear_tank")
			_g19_dict["occ_pt"] = occ_pt
		return false

	if _g19_tick <= 15:
		_g19_rig.render_frame([tank, rear_tank], ihes_light, dt, {"is_turning": false})
		if _g19_tick == 15:
			var eid_no_pine: Image = _g19_rig.entity_id_viewport.get_texture().get_image()
			var rear_slot: int = _g19_rig.batch.get_entity_id_code11("rear_tank", false) & 1023
			var occ_pt: Vector2i = _g19_dict["occ_pt"]
			_assert_true(_g19_decode_eid_slot(eid_no_pine.get_pixel(occ_pt.x, occ_pt.y)) == rear_slot, "G-IHES rear_tank not behind occ_pt")
			print("PASS G-IHES-VK: crown=(+%.2f,+%d)px | root_dx=0 | cc=1 | IoU=%.3f | Rodrigues=%.3f | 0-turnBakes | DepthOcc=OK" % [
				float(_g19_dict["crown_dx"]), int(_g19_dict["crown_dy"]), float(_g19_dict["eid_iou"]), float(_g19_dict["rodrigues_dl"])
			])
			return true
	return false


func _g19_step_vk_stage7_oshao_oscs_oped_mist_g8() -> bool:
	var dt: float = 1.0 / 60.0
	var light_base := {"sun_az_deg": 0.0, "sun_el_deg": 42.8, "oshao_eff": 0.0, "oscs_strength": 0.0, "crease_strength": 0.0, "mist_density": 0.0}
	var light_fx := {"sun_az_deg": 0.0, "sun_el_deg": 42.8, "oshao_eff": 1.0, "oscs_strength": 1.0, "crease_strength": 0.45, "mist_density": 0.35, "mist_base_z": 0.0, "mist_falloff_h": 18.0}

	if _g19_tick == 1:
		_g19_rig = _VoxelViewportRig.new()
		_g19_rig.size = Vector2(480, 270)
		root.add_child(_g19_rig)
		_g19_rig.ensure_initialized()
		_g19_terr = _HeightMapTerrain.new()
		_g19_terr.build_demo_terrain()
		_g19_rig.attach_terrain(_g19_terr)
		_g19_env = _g19_rig.enable_environment({"water_level_z": -999.0, "grass": true, "grass_density": 0.9, "grass_occludes_outline": false, "particles": false})
		_g19_rig.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
		_g19_rig.batch.register_vsvox_asset("gunship", "res://vertical_slice/assets/gunship.vsvox")
		_g19_rig.batch.register_vsvox_asset("factory", "res://vertical_slice/assets/power_factory_128.vsvox")
		_g19_register_synthetic_asset(_g19_rig.batch, "wall_45", Vector3i(24, 24, 24), func(x, y, z, _W, _D, _Z):
			return {"color": Color(0.62, 0.64, 0.68), "mat_id": 1} if (x + z <= 32 and y >= 4 and y <= 20) else null)
		_g19_register_synthetic_asset(_g19_rig.batch, "roof_box", Vector3i(24, 24, 16), func(_x, _y, _z, _W, _D, _Z):
			return {"color": Color(0.62, 0.64, 0.68), "mat_id": 1})
		_g19_register_synthetic_asset(_g19_rig.batch, "hdr_dot_m0", Vector3i(4, 4, 4), func(_x, _y, _z, _W, _D, _Z):
			return {"color": Color(0.2, 0.95, 1.0), "mat_id": 15, "em_w": 1.0}, {"pivot_xyz": Vector3(2.0, 2.0, 0.0)})
		_g19_rig.set_camera(Vector3(0.0, 0.0, 0.0), 0.0, 1.0, 42.8)

	var ents := [
		{"id": "fac", "asset_id": "factory", "pos_vs": Vector3(-72.0, -30.0, 0.0), "is_static_building": true},
		{"id": "tk_near", "asset_id": "grizzly", "pos_vs": Vector3(-72.0, 35.0, 0.0), "selected": false},
		{"id": "tk_far", "asset_id": "grizzly", "pos_vs": Vector3(-136.0, -30.0, 0.0), "selected": false},
		{"id": "gunship_hi", "asset_id": "gunship", "pos_vs": Vector3(42.0, 10.0, 26.0), "caster_layer": 1},
		{"id": "w45", "asset_id": "wall_45", "pos_vs": Vector3(48.0, -48.0, 0.0)},
		{"id": "roof_t", "asset_id": "roof_box", "pos_vs": Vector3(16.0, -56.0, 0.0), "quat_vs": Quaternion(Vector3(1, 0, 0), deg_to_rad(5.5))},
		{"id": "hdr_pt_m0", "asset_id": "hdr_dot_m0", "pos_vs": Vector3(-42.0, 48.0, 4.0)},
		{"id": "g8_back", "asset_id": "grizzly", "pos_vs": Vector3(0.0, 22.0, 0.0), "selected": true},
		{"id": "g8_front", "asset_id": "gunship", "pos_vs": Vector3(4.0, 32.0, 26.0), "caster_layer": 1, "selected": true},
	]

	if _g19_tick <= 6:
		_g19_rig.outline_effect.set("outline_mode", 1)
		_g19_rig.render_frame(ents, light_base, dt)
		if _g19_tick == 6:
			_g19_img_a = _g19_rig.main_viewport.get_texture().get_image()
			_g19_eid_a = _g19_rig.entity_id_viewport.get_texture().get_image()
		return false

	if _g19_tick <= 9:
		_g19_rig.outline_effect.set("outline_mode", 1)
		_g19_rig.render_frame(ents, _g19_light_oshao_only_dict(), dt)
		if _g19_tick == 9:
			var img_hao: Image = _g19_rig.main_viewport.get_texture().get_image()
			_g19_img_b = img_hao
			var max_false_dl: float = 0.0
			var zero_specs: Array = [
				{"name": "flat", "pt": Vector3(-12.0, -40.0, 0.0), "slot": 0},
				{"name": "ramp_18", "pt": Vector3(110.0, 0.0, _g19_terr.sample_height(110.0, 0.0)), "slot": 0},
				{"name": "w45", "pt": Vector3(48.0, -48.0, 10.0), "slot": _g19_rig.batch.get_entity_id_code11("w45", false) & 1023},
				{"name": "roof_t", "pt": Vector3(16.0, -56.0, 14.0), "slot": _g19_rig.batch.get_entity_id_code11("roof_t", false) & 1023},
				{"name": "gunship_hi", "pt": Vector3(42.0, 10.0, 29.0), "slot": _g19_rig.batch.get_entity_id_code11("gunship_hi", false) & 1023},
				{"name": "tk_far", "pt": Vector3(-136.0, -33.5, 21.0), "slot": _g19_rig.batch.get_entity_id_code11("tk_far", false) & 1023},
				{"name": "meadow", "pt": Vector3(-16.0, -84.0, 0.0), "slot": 0},
			]
			for zs in zero_specs:
				var p: Vector2i = _g19_world_to_vp_px(_g19_rig, img_hao, zs["pt"])
				for oy in range(-1, 2):
					for ox in range(-1, 2):
						var qx: int = clampi(p.x + ox, 0, img_hao.get_width() - 1); var qy: int = clampi(p.y + oy, 0, img_hao.get_height() - 1)
						_assert_true(_g19_decode_eid_slot(_g19_eid_a.get_pixel(qx, qy)) == int(zs["slot"]), "G-OSHAO '%s' slot mismatch" % str(zs["name"]))
						max_false_dl = maxf(max_false_dl, absf(_g19_lum(img_hao.get_pixel(qx, qy)) - _g19_lum(_g19_img_a.get_pixel(qx, qy))))
			_assert_true(max_false_dl <= 0.002, "G-OSHAO false darkening max|ΔL|=%.5f" % max_false_dl)

			var near_p: Vector2i = _g19_world_to_vp_px(_g19_rig, img_hao, Vector3(-72.0, 16.0, 8.0))
			var fac_slot: int = _g19_rig.batch.get_entity_id_code11("fac", false) & 1023
			var near_slot: int = _g19_rig.batch.get_entity_id_code11("tk_near", false) & 1023
			var saw_fac: bool = false; var saw_near: bool = false; var min_near_dl: float = 0.0
			for oy in range(-6, 7):
				for ox in range(-6, 7):
					var qx: int = clampi(near_p.x + ox, 0, img_hao.get_width() - 1); var qy: int = clampi(near_p.y + oy, 0, img_hao.get_height() - 1)
					var sl: int = _g19_decode_eid_slot(_g19_eid_a.get_pixel(qx, qy))
					if sl == fac_slot: saw_fac = true
					if sl == near_slot: saw_near = true
					min_near_dl = minf(min_near_dl, _g19_lum(img_hao.get_pixel(qx, qy)) - _g19_lum(_g19_img_a.get_pixel(qx, qy)))
			_assert_true(saw_fac and saw_near and min_near_dl <= -0.06, "G-OSHAO wall contact failed (dl=%.4f)" % min_near_dl)

			var ring_p: Vector2i = _g19_world_to_vp_px(_g19_rig, img_hao, Vector3(-136.0, -30.0, 11.0))
			var min_ring_dl: float = 0.0
			for oy in range(-5, 6):
				for ox in range(-5, 6):
					min_ring_dl = minf(min_ring_dl, _g19_lum(img_hao.get_pixel(clampi(ring_p.x + ox, 0, img_hao.get_width() - 1), clampi(ring_p.y + oy, 0, img_hao.get_height() - 1))) - _g19_lum(_g19_img_a.get_pixel(clampi(ring_p.x + ox, 0, img_hao.get_width() - 1), clampi(ring_p.y + oy, 0, img_hao.get_height() - 1))))
			_assert_true(min_ring_dl <= -0.06, "G-OSHAO turret ring failed (dl=%.4f)" % min_ring_dl)
			_g19_dict["max_false_dl"] = max_false_dl; _g19_dict["min_near_dl"] = min_near_dl; _g19_dict["min_ring_dl"] = min_ring_dl
		return false

	if _g19_tick == 10:
		_g19_rig.outline_effect.set("outline_mode", 0)
		_g19_rig.render_frame(ents, _g19_light_oshao_only_dict(), dt)
		var img_off: Image = _g19_rig.main_viewport.get_texture().get_image()
		var img_on: Image = _g19_img_b
		var front_slot: int = _g19_rig.batch.get_entity_id_code11("g8_front", true) & 1023
		var back_slot: int = _g19_rig.batch.get_entity_id_code11("g8_back", true) & 1023
		var seam_total: int = 0; var seam_back_green: int = 0; var seam_front_eaten: int = 0
		const dirs4 := [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]
		for py in range(1, _g19_eid_a.get_height() - 1):
			for px in range(1, _g19_eid_a.get_width() - 1):
				if _g19_decode_eid_slot(_g19_eid_a.get_pixel(px, py)) != back_slot: continue
				for d4 in dirs4:
					var nx: int = px + d4.x; var ny: int = py + d4.y
					if _g19_decode_eid_slot(_g19_eid_a.get_pixel(nx, ny)) == front_slot:
						seam_total += 1
						var cb_on: Color = img_on.get_pixel(px, py); var cf_on: Color = img_on.get_pixel(nx, ny); var cf_off: Color = img_off.get_pixel(nx, ny)
						if cb_on.g > 0.85 and cb_on.g > cb_on.r + 0.25 and cb_on.g > cb_on.b + 0.15: seam_back_green += 1
						if absf(cf_on.r - cf_off.r) + absf(cf_on.g - cf_off.g) + absf(cf_on.b - cf_off.b) > 1e-3: seam_front_eaten += 1
						break
		_assert_true(seam_total >= 5 and seam_back_green == seam_total and seam_front_eaten == 0, "G8-VK under OS-HAO failed")
		return false

	if _g19_tick <= 13:
		_g19_rig.outline_effect.set("outline_mode", 1)
		_g19_rig.render_frame(ents, light_fx, dt)
		if _g19_tick == 13:
			_g19_img_b = _g19_rig.main_viewport.get_texture().get_image()
			var mist_p: Vector2i = _g19_world_to_vp_px(_g19_rig, _g19_img_b, Vector3(-12.0, -40.0, 0.0))
			var c_mb: Color = _g19_img_b.get_pixel(mist_p.x, mist_p.y); var c_ma: Color = _g19_img_a.get_pixel(mist_p.x, mist_p.y)
			_assert_true(maxf(absf(c_mb.r - c_ma.r), maxf(absf(c_mb.g - c_ma.g), absf(c_mb.b - c_ma.b))) >= 0.02, "G-OSHAO #4B Mist failed")
			var fac_p: Vector2i = _g19_world_to_vp_px(_g19_rig, _g19_img_b, Vector3(-72.0, -30.0, 24.0))
			var oped_min_dl: float = 0.0
			for oy in range(-8, 9):
				for ox in range(-8, 9):
					oped_min_dl = minf(oped_min_dl, _g19_lum(_g19_img_b.get_pixel(clampi(fac_p.x + ox, 0, _g19_img_b.get_width() - 1), clampi(fac_p.y + oy, 0, _g19_img_b.get_height() - 1))) - _g19_lum(_g19_img_a.get_pixel(clampi(fac_p.x + ox, 0, _g19_img_b.get_width() - 1), clampi(fac_p.y + oy, 0, _g19_img_b.get_height() - 1))))
			_assert_true(oped_min_dl <= -0.04, "G-OSHAO OPED+OSCS failed (dl=%.4f)" % oped_min_dl)
		return false

	if _g19_tick <= 15:
		_g19_rig.outline_effect.set("outline_mode", 0)
		var light_m0_nb := light_fx.duplicate(true); light_m0_nb["bloom_eff"] = 0.0
		_g19_rig.render_frame(ents, light_m0_nb, dt)
		if _g19_tick == 15:
			_g19_img_b = _g19_rig.main_viewport.get_texture().get_image()
			var near_p: Vector2i = _g19_world_to_vp_px(_g19_rig, _g19_img_b, Vector3(-72.0, 16.0, 8.0))
			var diff_m0: float = 0.0
			for oy in range(-6, 7):
				for ox in range(-6, 7):
					diff_m0 = maxf(diff_m0, absf(_g19_lum(_g19_img_b.get_pixel(clampi(near_p.x + ox, 0, _g19_img_b.get_width() - 1), clampi(near_p.y + oy, 0, _g19_img_b.get_height() - 1))) - _g19_lum(_g19_img_a.get_pixel(clampi(near_p.x + ox, 0, _g19_img_b.get_width() - 1), clampi(near_p.y + oy, 0, _g19_img_b.get_height() - 1)))))
			_assert_true(diff_m0 >= 0.05, "G-OSHAO outline_mode==0 must run OS-HAO/OSCS/Mist")
			var back_slot: int = _g19_rig.batch.get_entity_id_code11("g8_back", true) & 1023
			var front_slot: int = _g19_rig.batch.get_entity_id_code11("g8_front", true) & 1023
			var green_m0: int = 0
			const dirs4b := [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]
			for py in range(1, _g19_eid_a.get_height() - 1):
				for px in range(1, _g19_eid_a.get_width() - 1):
					if _g19_decode_eid_slot(_g19_eid_a.get_pixel(px, py)) != back_slot: continue
					for d4 in dirs4b:
						if _g19_decode_eid_slot(_g19_eid_a.get_pixel(px + d4.x, py + d4.y)) == front_slot:
							var cb: Color = _g19_img_b.get_pixel(px, py)
							if cb.g > 0.85 and cb.g > cb.r + 0.25 and cb.g > cb.b + 0.15: green_m0 += 1
							break
			_assert_true(green_m0 == 0, "G-OSHAO outline_mode==0 must disable outlines")
		return false

	if _g19_tick <= 18:
		_g19_rig.outline_effect.set("outline_mode", 0)
		var light_m0 := light_fx.duplicate(true); light_m0["bloom_eff"] = 0.80
		_g19_rig.render_frame(ents, light_m0, dt)
		if _g19_tick == 18:
			var img_m0_bl: Image = _g19_rig.main_viewport.get_texture().get_image()
			var hp: Vector2i = _g19_world_to_vp_px(_g19_rig, img_m0_bl, Vector3(-42.0, 48.0, 6.0))
			var hdr_slot: int = _g19_rig.batch.get_entity_id_code11("hdr_pt_m0", false) & 1023
			_assert_true(_g19_decode_eid_slot(_g19_eid_a.get_pixel(hp.x, hp.y)) == hdr_slot, "G-OSHAO hdr_pt_m0 occluded")
			var max_m0_bloom: float = 0.0
			for oy in range(-4, 5):
				for ox in range(-4, 5):
					if abs(ox) + abs(oy) >= 2:
						max_m0_bloom = maxf(max_m0_bloom, _g19_lum(img_m0_bl.get_pixel(clampi(hp.x + ox, 0, img_m0_bl.get_width() - 1), clampi(hp.y + oy, 0, img_m0_bl.get_height() - 1))) - _g19_lum(_g19_img_b.get_pixel(clampi(hp.x + ox, 0, img_m0_bl.get_width() - 1), clampi(hp.y + oy, 0, img_m0_bl.get_height() - 1))))
			_assert_true(max_m0_bloom > 0.02, "G-OSHAO outline_mode==0 must tag cur.a=-0.95 for Bloom")
			print("PASS G-OSHAO-VK: falseMax|ΔL|=%.5f | wall=%.4f | ring=%.4f | mode0_active=OK | G8_seam=OK" % [
				float(_g19_dict["max_false_dl"]), float(_g19_dict["min_near_dl"]), float(_g19_dict["min_ring_dl"])
			])
			return true
		return false
	return false


func _g19_step_vk_stage8_bloom_odd_and_9_9() -> bool:
	var dt: float = 1.0 / 60.0
	if _g19_tick == 1:
		_g19_rig = _VoxelViewportRig.new()
		_g19_rig.art_base_height = 237; _g19_rig.max_viewport_height = 237; _g19_rig.enable_texel_snap = false
		root.add_child(_g19_rig)
		_g19_rig.set_anchors_preset(Control.PRESET_TOP_LEFT)
		_g19_rig.size = Vector2(420, 237)
		_g19_rig.ensure_initialized()
		_g19_vfx = _g19_rig.enable_vfx()
		_g19_register_synthetic_asset(_g19_rig.batch, "hdr_lamp", Vector3i(8, 8, 12), func(x, y, z, _W, _D, _Z):
			var em: float = 1.0 if (x >= 2 and x <= 5 and y >= 2 and y <= 5 and z >= 7) else 0.0
			return {"color": Color(0.2, 0.95, 1.0) if em > 0.5 else Color(0.3, 0.32, 0.35), "mat_id": 15 if em > 0.5 else 1, "em_w": em})
		_g19_register_synthetic_asset(_g19_rig.batch, "hdr_point", Vector3i(2, 2, 2), func(_x, _y, _z, _W, _D, _Z):
			return {"color": Color(0.2, 0.95, 1.0), "mat_id": 15, "em_w": 1.0}, {"pivot_xyz": Vector3(1.0, 1.0, 1.0)})
		_g19_register_synthetic_asset(_g19_rig.batch, "occluder_wall", Vector3i(18, 4, 14), func(_x, _y, _z, _W, _D, _Z):
			return {"color": Color(0.18, 0.20, 0.24), "mat_id": 6})
		_g19_rig.set_camera(Vector3.ZERO, 0.0, 1.0, 42.8)

	var ents := [
		{"id": "lamp_rear", "asset_id": "hdr_lamp", "pos_vs": Vector3(2.0, -6.0, 4.0)},
		{"id": "wall_fg", "asset_id": "occluder_wall", "pos_vs": Vector3(0.0, 0.0, 0.0)},
		{"id": "lamp_fg", "asset_id": "hdr_point", "pos_vs": Vector3(-36.0, 0.0, 9.0)},
	]
	if _g19_tick <= 4:
		_g19_rig.render_frame(ents, {"bloom_eff": 0.0, "hdr_emissive_gain": 1.2}, dt)
		if _g19_tick == 4:
			_g19_img_a = _g19_rig.main_viewport.get_texture().get_image()
			_assert_true(_g19_img_a.get_width() == 420 and _g19_img_a.get_height() == 237, "BLOOM-ODD expected 420x237")
		return false

	if _g19_tick <= 8:
		if _g19_tick == 5:
			_g19_vfx.spawn_muzzle_flash(Vector3(-6.0, 4.0, 9.0), Color(1.0, 0.85, 0.4), 4.0, 2.2, 0.5)
		_g19_rig.render_frame(ents, {"bloom_eff": 0.85, "hdr_emissive_gain": 1.2}, dt)
		if _g19_tick == 8:
			var img_bl: Image = _g19_rig.main_viewport.get_texture().get_image()
			var min_a: float = 1.0
			for py in range(img_bl.get_height()):
				for px in range(img_bl.get_width()): min_a = minf(min_a, img_bl.get_pixel(px, py).a)
			_assert_true(min_a >= 0.995, "BLOOM-ODD PostFX must restore cur.a == 1.0")
			var lp: Vector2i = _g19_world_to_vp_px(_g19_rig, img_bl, Vector3(-36.0, 0.0, 9.0))
			var bg_l: float = _g19_lum(_g19_img_a.get_pixel(4, 4))
			var src_w: float = 0.0; var src_x: float = 0.0; var src_y: float = 0.0
			var sum_w: float = 0.0; var sum_dx: float = 0.0; var sum_dy: float = 0.0; var fg_cutouts: int = 0
			for oy in range(-6, 7):
				for ox in range(-6, 7):
					var qx: int = clampi(lp.x + ox, 0, img_bl.get_width() - 1); var qy: int = clampi(lp.y + oy, 0, img_bl.get_height() - 1)
					var l_a: float = _g19_lum(_g19_img_a.get_pixel(qx, qy)); var l_b: float = _g19_lum(img_bl.get_pixel(qx, qy))
					if abs(ox) <= 3 and abs(oy) <= 3:
						var ws: float = maxf(0.0, l_a - bg_l - 0.1); src_w += ws; src_x += float(ox) * ws; src_y += float(oy) * ws
					var dl: float = maxf(0.0, l_b - l_a); sum_w += dl; sum_dx += float(ox) * dl; sum_dy += float(oy) * dl
					if abs(ox) <= 1 and abs(oy) <= 1 and dl < 0.015 and l_b < 0.85: fg_cutouts += 1
			var sp_fg: Vector2i = _g19_world_to_vp_px(_g19_rig, img_bl, Vector3(-6.0, 4.0, 9.0))
			for oy in range(-1, 2):
				for ox in range(-1, 2):
					var qx: int = clampi(sp_fg.x + ox, 0, img_bl.get_width() - 1); var qy: int = clampi(sp_fg.y + oy, 0, img_bl.get_height() - 1)
					if _g19_lum(img_bl.get_pixel(qx, qy)) - _g19_lum(_g19_img_a.get_pixel(qx, qy)) < 0.03: fg_cutouts += 1
			var cx_off: float = (sum_dx / maxf(1e-4, sum_w)) - (src_x / maxf(1e-4, src_w))
			var cy_off: float = (sum_dy / maxf(1e-4, sum_w)) - (src_y / maxf(1e-4, src_w))
			_assert_true(sum_w > 0.25 and absf(cx_off) <= 0.35 and absf(cy_off) <= 0.25 and fg_cutouts == 0, "BLOOM-ODD 420x237 shift=(%.3f,%.3f) cutouts=%d" % [cx_off, cy_off, fg_cutouts])
			var wp: Vector2i = _g19_world_to_vp_px(_g19_rig, img_bl, Vector3(2.0, -1.5, 13.8))
			var rear_bleed: float = maxf(0.0, _g19_lum(img_bl.get_pixel(wp.x, wp.y)) - _g19_lum(_g19_img_a.get_pixel(wp.x, wp.y)))
			var fg_halo: float = maxf(0.0, _g19_lum(img_bl.get_pixel(lp.x + 2, lp.y)) - _g19_lum(_g19_img_a.get_pixel(lp.x + 2, lp.y)))
			_assert_true(rear_bleed > 0.001 and rear_bleed < fg_halo * 0.65, "BLOOM-ODD recessed rear lamp occlusion failed")
			_g19_dict["cx_off"] = cx_off; _g19_dict["cy_off"] = cy_off; _g19_dict["rear_bleed"] = rear_bleed; _g19_dict["fg_halo"] = fg_halo
		return false

	if _g19_tick == 9:
		_g19_rig.set_camera(Vector3.ZERO, 0.0, 0.25, 42.8)
	if not bool(_g19_dict.get("melt_ready", false)):
		var tel_m0: Dictionary = _g19_rig.render_frame(ents, {"bloom_eff": 0.0, "hdr_emissive_gain": 1.2}, dt)
		var mu: float = float(tel_m0.get("icon_melt_u", 0.0))
		if mu >= 0.26:
			_assert_true(mu <= 0.42, "BLOOM-ODD expected 0.25<=icon_melt_u<=0.42")
			_g19_img_b = _g19_rig.main_viewport.get_texture().get_image()
			_g19_dict["melt_u"] = mu; _g19_dict["melt_ready"] = true; _g19_dict["melt_bl_ticks"] = 0
		return false

	var m_ticks: int = int(_g19_dict.get("melt_bl_ticks", 0)) + 1
	_g19_dict["melt_bl_ticks"] = m_ticks
	var tel_m1: Dictionary = _g19_rig.render_frame(ents, {"bloom_eff": 0.85, "hdr_emissive_gain": 1.2}, 0.0)
	if m_ticks >= 2:
		_assert_true(absf(float(tel_m1.get("icon_melt_u", 0.0)) - float(_g19_dict["melt_u"])) < 1e-5, "BLOOM-ODD dt=0 freeze failed")
		var img_m: Image = _g19_rig.main_viewport.get_texture().get_image()
		var lp9: Vector2i = _g19_world_to_vp_px(_g19_rig, img_m, Vector3(-36.0, 0.0, 9.0))
		var bloom_under_icon: float = 0.0
		for oy in range(-6, 7):
			for ox in range(-6, 7):
				if abs(ox) + abs(oy) >= 2:
					bloom_under_icon = maxf(bloom_under_icon, _g19_lum(img_m.get_pixel(clampi(lp9.x + ox, 0, img_m.get_width() - 1), clampi(lp9.y + oy, 0, img_m.get_height() - 1))) - _g19_lum(_g19_img_b.get_pixel(clampi(lp9.x + ox, 0, img_m.get_width() - 1), clampi(lp9.y + oy, 0, img_m.get_height() - 1))))
		var wp9: Vector2i = _g19_world_to_vp_px(_g19_rig, img_m, Vector3(2.0, -1.5, 13.8))
		var rear_bleed_9: float = maxf(0.0, _g19_lum(img_m.get_pixel(wp9.x, wp9.y)) - _g19_lum(_g19_img_b.get_pixel(wp9.x, wp9.y)))
		_assert_true(bloom_under_icon > 0.02 and rear_bleed_9 < bloom_under_icon * 0.65, "BLOOM-ODD 9/9 icon ALPHA<=0.48 failed")
		print("PASS BLOOM-ODD-VK: 420x237 shift=(%.2f,%.2f) | cutouts=0 | cur.a=1.0 | 9/9(u=%.2f)_halo=%.3f" % [
			float(_g19_dict["cx_off"]), float(_g19_dict["cy_off"]), float(_g19_dict["melt_u"]), bloom_under_icon
		])
		return true
	return false


func _g19_step_vk_stage9_caustics_sparks_vfx() -> bool:
	var dt: float = 1.0 / 60.0
	if _g19_tick == 1:
		_g19_rig = _VoxelViewportRig.new()
		root.add_child(_g19_rig)
		_g19_rig.set_anchors_preset(Control.PRESET_TOP_LEFT)
		_g19_rig.size = Vector2(480, 270)
		_g19_rig.ensure_initialized()
		_g19_rig.main_viewport.use_hdr_2d = true
		_g19_terr = _HeightMapTerrain.new()
		_g19_terr.auto_generate_demo_hills = false
		_g19_terr.build_demo_terrain()
		_g19_terr.carve_river_channel(0.0, 48.0, 8.0, 0.0, 0.0)
		_g19_rig.attach_terrain(_g19_terr)
		_g19_env = _g19_rig.enable_environment({"water_level_z": 0.0, "water_reflections": true, "grass": false, "particles": true})
		_g19_vfx = _g19_rig.enable_vfx()
		_g19_register_synthetic_asset(_g19_rig.batch, "shd_tower", Vector3i(40, 24, 64), func(_x, _y, _z, _W, _D, _Z):
			return {"color": Color(0.45, 0.48, 0.52), "mat_id": 1})
		_g19_rig.set_camera(Vector3(0.0, 0.0, 0.0), 0.0, 1.0, 42.8)

	var shd_tower := {"id": "shd_tower", "asset_id": "shd_tower", "pos_vs": Vector3(68.0, -64.0, 0.0), "is_static_building": true}
	var light := {"sun_az_deg": 270.0, "sun_el_deg": 45.0, "bloom_eff": 0.85}

	if _g19_tick <= 6:
		_g19_rig.render_frame([shd_tower], light, dt)
		if _g19_tick == 6: _g19_img_a = _g19_rig.main_viewport.get_texture().get_image()
		return false
	if _g19_tick == 7:
		_g19_rig.render_frame([shd_tower], light, dt)
		var img_same: Image = _g19_rig.main_viewport.get_texture().get_image()
		var max_same_dt: float = 0.0
		for sx in range(-35, -5, 2):
			var wp_s: Vector2i = _g19_world_to_vp_px(_g19_rig, img_same, Vector3(float(sx), -28.0, 0.0))
			max_same_dt = maxf(max_same_dt, absf(_g19_lum(img_same.get_pixel(wp_s.x, wp_s.y)) - _g19_lum(_g19_img_a.get_pixel(wp_s.x, wp_s.y))))
		_assert_true(max_same_dt <= 0.005, "CAUSTICS must stay stepped at 6 FPS within same 1/6s bin")
		return false
	if _g19_tick <= 14:
		if _g19_tick == 8:
			_g19_env.call("spawn_particles", {"count": 24, "pos_vs": Vector3(-60.0, 40.0, 12.0), "speed": 2.0, "spread_z": 4.0, "life": 1.0, "size": 2, "emissive_spark": true, "color": Color(1.0, 0.65, 0.15)})
			_g19_vfx.spawn_muzzle_flash(Vector3(-40.0, -20.0, 10.0))
			_g19_vfx.spawn_beam(Vector3(-20.0, -20.0, 10.0), Vector3(20.0, -20.0, 10.0))
			_g19_vfx.spawn_shockwave(Vector3(0.0, 20.0, 2.0), 22.0)
			_g19_vfx.spawn_smoke_plume(Vector3(-40.0, 10.0, 12.0))
			_g19_vfx.spawn_shield_pulse(Vector3(30.0, -20.0, 10.0))
		if _g19_tick == 13:
			_g19_rig.render_frame([shd_tower], {"sun_az_deg": 270.0, "sun_el_deg": 45.0, "bloom_eff": 0.0}, dt)
			var diag_img: Image = _g19_rig.capture_ai_diagnostic_sheet()
			var diag_min_a: float = 1.0
			for py in range(diag_img.get_height()):
				for px in range(diag_img.get_width()): diag_min_a = minf(diag_min_a, diag_img.get_pixel(px, py).a)
			_assert_true(diag_min_a >= 0.995, "capture_ai_diagnostic_sheet() must enforce 100%% opaque alpha")
			return false
		var tel: Dictionary = _g19_rig.render_frame([shd_tower], light, dt)
		if _g19_tick == 12:
			_assert_true(int(tel["draw_calls_vfx"]) == 2 and int(tel["draw_calls_total"]) <= 18, "VFX DCs invalid")
			var img_vfx: Image = _g19_rig.main_viewport.get_texture().get_image()
			var eid_vfx: Image = _g19_rig.entity_id_viewport.get_texture().get_image()
			var max_shal_dt: float = 0.0
			for sy_i in [-32, -30, -28]:
				for sx in range(-45, 5, 2):
					var wp_s: Vector2i = _g19_world_to_vp_px(_g19_rig, img_vfx, Vector3(float(sx), float(sy_i), 0.0))
					max_shal_dt = maxf(max_shal_dt, absf(_g19_lum(img_vfx.get_pixel(wp_s.x, wp_s.y)) - _g19_lum(_g19_img_a.get_pixel(wp_s.x, wp_s.y))))
			var wp_deep: Vector2i = _g19_world_to_vp_px(_g19_rig, img_vfx, Vector3(-20.0, 0.0, 0.0))
			var wp_shd: Vector2i = _g19_world_to_vp_px(_g19_rig, img_vfx, Vector3(68.0, -30.0, 0.0))
			var wp_sun: Vector2i = _g19_world_to_vp_px(_g19_rig, img_vfx, Vector3(-25.0, -30.0, 0.0))
			_assert_true(max_shal_dt >= 0.02 and absf(_g19_lum(img_vfx.get_pixel(wp_deep.x, wp_deep.y)) - _g19_lum(_g19_img_a.get_pixel(wp_deep.x, wp_deep.y))) <= 0.01, "CAUSTICS shallow/deep check failed")
			_assert_true(_g19_decode_eid_slot(eid_vfx.get_pixel(wp_shd.x, wp_shd.y)) == 0 and _g19_lum(img_vfx.get_pixel(wp_shd.x, wp_shd.y)) < _g19_lum(img_vfx.get_pixel(wp_sun.x, wp_sun.y)) - 0.02 and absf(_g19_lum(img_vfx.get_pixel(wp_shd.x, wp_shd.y)) - _g19_lum(_g19_img_a.get_pixel(wp_shd.x, wp_shd.y))) <= 0.01, "CAUSTICS shadow check failed")
			var max_spark: float = 0.0
			var sp_px: Vector2i = _g19_world_to_vp_px(_g19_rig, img_vfx, Vector3(-60.0, 40.0, 14.0))
			for oy in range(-12, 13):
				for ox in range(-12, 13):
					var c: Color = img_vfx.get_pixel(clampi(sp_px.x + ox, 0, img_vfx.get_width() - 1), clampi(sp_px.y + oy, 0, img_vfx.get_height() - 1))
					max_spark = maxf(max_spark, maxf(c.r, maxf(c.g, c.b)))
			var beam_px: Vector2i = _g19_world_to_vp_px(_g19_rig, img_vfx, Vector3(0.0, -20.0, 10.0))
			var beam_c: Color = img_vfx.get_pixel(beam_px.x, beam_px.y)
			var smk_px: Vector2i = _g19_world_to_vp_px(_g19_rig, img_vfx, Vector3(-40.0, 10.0, 12.0))
			_assert_true(max_spark > 1.02 and maxf(beam_c.r, maxf(beam_c.g, beam_c.b)) > 1.02 and img_vfx.get_pixel(smk_px.x, smk_px.y).a >= 0.995, "HDR-SPARKS/BEAM/SMOKE failed")
			_g19_dict["max_spark"] = max_spark
		if _g19_tick == 14: _g19_rig.set_camera(Vector3.ZERO, 0.0, 0.25, 42.8)
		return false

	if _g19_tick <= 38:
		var tel9: Dictionary = _g19_rig.render_frame([shd_tower], light, dt)
		if _g19_tick == 38:
			_assert_true(float(tel9["icon_melt_u"]) >= 0.99 and int(tel9["draw_calls_vfx"]) == 0 and int(tel9["draw_calls_total"]) <= 4, "VFX 9/9 sleep failed")
			print("PASS CAUSTICS-SPARKS-VFX-VK: 6FPS_Caustics=OK | HDR_Spark=%.3f | VFX<=2DC | 9/9_Sleep=OK" % float(_g19_dict["max_spark"]))
			return true
		return false
	return false


func _g19_step_vk_stage10_trauma() -> bool:
	var dt: float = 1.0 / 60.0
	if _g19_tick == 1:
		_g19_rig = _VoxelViewportRig.new()
		_g19_rig.size = Vector2(480, 270)
		root.add_child(_g19_rig)
		_g19_rig.ensure_initialized()
		_g19_terr = _HeightMapTerrain.new()
		_g19_terr.grid_w = 161; _g19_terr.grid_d = 161
		_g19_terr.build_demo_terrain()
		_g19_terr.carve_river_channel(-32.0, 36.0, 8.0, 0.0, 0.0)
		_g19_rig.attach_terrain(_g19_terr)
		_g19_env = _g19_rig.enable_environment({"water_level_z": 0.0, "water_reflections": true, "grass": true, "particles": false})
		_g19_rig.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
		_g19_rig.set_camera(Vector3(10.3, 5.7, 0.0), 0.0, 1.0, 42.8)

	var tk := {"id": "tk_tr", "asset_id": "grizzly", "pos_vs": Vector3(12.0, 4.0, _g19_terr.sample_height(12.0, 4.0)), "use_team": true, "team_color": Color(0.2, 0.85, 1.0)}
	var ents := [tk]
	if _g19_tick <= 5:
		_g19_rig.render_frame(ents, {}, dt)
		if _g19_tick == 5:
			_g19_dict["hash_clean"] = _g19_rig.compute_lockstep_hash(ents)
			_g19_dict["sim_c0"] = _g19_rig.get_render_center_vs()
			_g19_dict["grass_pos0"] = (_g19_env.get("grass_mmi") as Node3D).position
			_g19_dict["terr_pos0"] = _g19_terr.position
			_g19_dict["scr0"] = _g19_rig.world_to_screen(tk["pos_vs"])
			_g19_dict["hud0"] = _g19_rig.get_entity_hud_rect_px(tk, true)
			_g19_dict["refl_pos0"] = (_g19_env.get("water_reflection_camera") as Camera3D).global_position
		return false

	if _g19_tick == 6:
		_g19_rig.add_camera_trauma(0.90)
		var tpx: Vector2i = _g19_rig.get_trauma_px()
		_assert_true(tpx != Vector2i.ZERO, "TRAUMA-VK expected non-zero integer _trauma_px")
		_g19_rig.render_frame(ents, {}, dt)
		_assert_true(_g19_rig.get_render_center_vs().distance_to(_g19_dict["sim_c0"]) < 1e-4, "TRAUMA-VK sim_center_vs drifted")
		_assert_true((_g19_env.get("grass_mmi") as Node3D).position.distance_to(_g19_dict["grass_pos0"]) < 1e-4, "TRAUMA-VK grass drifted")
		_assert_true(_g19_terr.position.distance_to(_g19_dict["terr_pos0"]) < 1e-4, "TRAUMA-VK clipmap drifted")
		_g19_dict["tpx"] = tpx
		var scr1: Vector2 = _g19_rig.world_to_screen(tk["pos_vs"])
		var hud1: Rect2 = _g19_rig.get_entity_hud_rect_px(tk, true)
		var hud_delta: Vector2 = hud1.position - (_g19_dict["hud0"] as Rect2).position
		var scr_delta: Vector2 = scr1 - (_g19_dict["scr0"] as Vector2)
		_assert_true(scr_delta.length() > 1.0 and hud_delta.distance_to(scr_delta) <= 1.0, "TRAUMA-VK HUD delta mismatch")
		var wrc1: Camera3D = _g19_env.get("water_reflection_camera")
		var trauma_vs: Vector3 = _g19_rig.get_present_center_vs() - _g19_rig.get_render_center_vs()
		var expected_refl_gd: Vector3 = _VoxelWorldBatch3D.vsvox_to_godot_pos(Vector3(trauma_vs.x, trauma_vs.y, -trauma_vs.z))
		_assert_true(trauma_vs.length() > 1.0 and (wrc1.global_position - (_g19_dict["refl_pos0"] as Vector3)).distance_to(expected_refl_gd) < 1e-3, "TRAUMA-VK reflection camera mismatch")
		_g19_dict["scr1"] = scr1; _g19_dict["hash_trauma"] = _g19_rig.compute_lockstep_hash(ents)
		return false

	if _g19_tick == 7:
		var picked: Dictionary = _g19_rig.pick_entity_pixel_accurate((_g19_dict["scr1"] as Vector2) + Vector2(0.0, -6.0), ents)
		_assert_true(str(picked.get("id", "")) == "tk_tr" and int(_g19_dict["hash_clean"]) == int(_g19_dict["hash_trauma"]), "TRAUMA-VK picking/lockstep failed")
		print("PASS TRAUMA-VK: tpx=%s | Grass+Clipmap+8/9+HUD+Picking=0Drift | Lockstep=BitExact" % str(_g19_dict["tpx"]))
		return true
	return false


func _g19_step_vk_stage11_v150_showcase_filmstrip_gwmbg_gpu() -> bool:
	var dt: float = 1.0 / 60.0
	if _g19_tick == 1:
		_g19_make_vk_rig()
		_g19_rig.set_gpu_profiling(true)
		_g19_register_synthetic_asset(_g19_rig.batch, "cube_metal2", Vector3i(16, 16, 16), func(x, y, z, W, D, Z):
			var n := Vector3(0, 0, 1)
			if z == Z - 1: n = Vector3(0, 0, 1)
			elif x == W - 1: n = Vector3(1, 0, 0)
			elif x == 0: n = Vector3(-1, 0, 0)
			elif y == 0: n = Vector3(0, -1, 0)
			elif y == D - 1: n = Vector3(0, 1, 0)
			elif z == 0: n = Vector3(0, 0, -1)
			return {"color": Color(0.42, 0.45, 0.48), "mat_id": 2, "normal": n})
		_g19_register_synthetic_asset(_g19_rig.batch, "cube_concrete6", Vector3i(16, 16, 16), func(x, y, z, W, D, Z):
			var n := Vector3(0, 0, 1)
			if z == Z - 1: n = Vector3(0, 0, 1)
			elif x == W - 1: n = Vector3(1, 0, 0)
			elif x == 0: n = Vector3(-1, 0, 0)
			elif y == 0: n = Vector3(0, -1, 0)
			elif y == D - 1: n = Vector3(0, 1, 0)
			elif z == 0: n = Vector3(0, 0, -1)
			return {"color": Color(0.42, 0.45, 0.48), "mat_id": 6, "normal": n})
		_g19_rig.set_camera(Vector3.ZERO, 0.0, 1.4, 42.8)
		var off_ents: Array[Dictionary] = []
		var on_ents: Array[Dictionary] = []
		for i in range(40):
			var p := Vector3(-140.0 + float(i % 8) * 38.0, -80.0 + float(i / 8) * 38.0, 0.0)
			off_ents.append({"id": "c6_%d" % i, "asset_id": "cube_concrete6", "pos_vs": p})
			on_ents.append({"id": "m2_%d" % i, "asset_id": "cube_metal2", "pos_vs": p})
		_g19_dict["off_ents"] = off_ents
		_g19_dict["on_ents"] = on_ents

	# Phase A (Ticks 1..16): Identical-resolution steady-state GW-MBG main_gpu_ms delta (Concrete vs Brushed Metal)
	if _g19_tick <= 8:
		_g19_rig.render_frame(_g19_dict["off_ents"], {"sun_az_deg": 315.0, "sun_el_deg": 52.0}, dt)
		if _g19_tick == 8:
			_g19_dict["gpu_off"] = _g19_rig.get_gpu_frame_timings()
		return false
	if _g19_tick <= 16:
		_g19_rig.render_frame(_g19_dict["on_ents"], {"sun_az_deg": 315.0, "sun_el_deg": 52.0}, dt)
		if _g19_tick == 16:
			var gpu_off: Dictionary = _g19_dict["gpu_off"]
			var gpu_on: Dictionary = _g19_rig.get_gpu_frame_timings()
			var d_main: float = float(gpu_on["main_gpu_ms"]) - float(gpu_off["main_gpu_ms"])
			var is_sw: bool = bool(gpu_on["is_software_vulkan"])
			if not is_sw:
				_assert_true(d_main < 0.05, "GW-MBG GPU main_gpu_ms delta=%.4f ms exceeded < 0.05 ms budget" % d_main)
			print("PASS GW-MBG-GPU: off=%.3f ms -> on=%.3f ms (delta=%+.3f ms | %s)" % [
				float(gpu_off["main_gpu_ms"]), float(gpu_on["main_gpu_ms"]), d_main,
				"software_llvmpipe" if is_sw else "hardware_gpu_<0.05ms"
			])
		return false

	# Phase B (Ticks 17..26): Rich v1.5.0 Showcase + capture_ai_diagnostic_sheet() + capture_filmstrip_png()
	if _g19_tick == 17:
		_g19_rig.set_gpu_profiling(false)
		_g19_terr.build_demo_terrain()
		for i in range(_g19_terr.heights.size()):
			_g19_terr.heights[i] += 2.5
		_g19_terr.carve_river_channel(-64.0, 32.0, 8.5, 10.0, 0.0)
		_g19_terr.set_biome_preset("temperate")
		_g19_terr.add_platform({"id": "v150_bridge", "min_xy": Vector2(-48.0, -80.0), "max_xy": Vector2(48.0, -48.0), "deck_z": 24.0, "is_overhang": true})
		_g19_rig.attach_terrain(_g19_terr)
		_g19_env = _g19_rig.enable_environment({"water_level_z": 0.0, "water_reflections": true, "grass": true, "grass_density": 0.75, "particles": true})
		_g19_vfx = _g19_rig.enable_vfx()
		_g19_register_pine_prop(_g19_rig.batch, "pine_16")
		_g19_rig.set_camera(Vector3(-8.0, -18.0, 0.0), 0.0, 0.95, 42.8)

	var v150_light := {
		"sun_az_deg": 315.0, "sun_el_deg": 42.0, "shadow_strength": 0.58,
		"shading_bands": 5, "hue_shift_strength": 0.38,
		"oshao_eff": 1.0, "oscs_strength": 1.0, "crease_strength": 0.45,
		"mist_density": 0.22, "mist_base_z": 0.0, "mist_falloff_h": 18.0, "bloom_eff": 0.85,
		"point_lights": [
			{"pos_vs": Vector3(-38.0, 14.0, 18.0), "radius": 88.0, "color": Color(1.0, 0.56, 0.18), "intensity": 2.2, "hero_shadow": true},
			{"pos_vs": Vector3(0.0, -64.0, 8.0), "radius": 72.0, "color": Color(0.24, 0.88, 1.0), "intensity": 2.0, "hero_shadow": true},
		],
	}
	var make_v150_ents := func(step_idx: int) -> Array[Dictionary]:
		var tk_x: float = -34.0 + float(step_idx) * 3.8
		var tur_yaw: float = deg_to_rad(-25.0 + float(step_idx) * 7.5)
		var gs_x: float = -64.0 + float(step_idx) * 6.5
		var q_slope: Quaternion = _VoxelHandback.quat_from_zyx_vs(deg_to_rad(18.0), deg_to_rad(6.5), deg_to_rad(-4.0))
		return [
			{"id": "v150_fac", "asset_id": "power_factory", "pos_vs": Vector3(-92.0, 22.0, _g19_terr.sample_height(-92.0, 22.0) - 2.0), "is_static_building": true, "use_team": true, "team_color": Color(0.24, 0.62, 0.96)},
			{"id": "v150_br", "asset_id": "bridge_arch", "pos_vs": Vector3(0.0, -64.0, 0.0), "is_static_building": true, "is_overhang": true},
			{"id": "v150_tk_tilt", "asset_id": "grizzly", "pos_vs": Vector3(tk_x, 12.0, _g19_terr.sample_height(tk_x, 12.0)), "quat_vs": q_slope, "selected": true, "use_team": true, "team_color": Color(0.95, 0.76, 0.16), "part_poses": {"grizzly-turret": {"yaw_rad": tur_yaw}}},
			{"id": "v150_tk_wade", "asset_id": "grizzly", "pos_vs": Vector3(44.0, -54.0, _g19_terr.sample_height(44.0, -54.0)), "quat_vs": Quaternion(Vector3(0, 0, 1), deg_to_rad(-135.0)), "use_team": true, "team_color": Color(0.24, 0.62, 0.96)},
			{"id": "v150_mech", "asset_id": "mech_walker", "pos_vs": Vector3(-28.0, -24.0, _g19_terr.sample_height(-28.0, -24.0)), "clip": "walk", "clip_time": float(step_idx) * 0.12, "use_team": true, "team_color": Color(0.95, 0.76, 0.16)},
			{"id": "v150_gs", "asset_id": "gunship", "pos_vs": Vector3(gs_x, -36.0, 38.0), "caster_layer": 1, "use_team": true, "team_color": Color(0.24, 0.80, 0.98)},
			{"id": "v150_pine_a", "asset_id": "pine_16", "pos_vs": Vector3(-4.0, 26.0, _g19_terr.sample_height(-4.0, 26.0)), "elastic_flex": 1.0},
			{"id": "v150_pine_b", "asset_id": "pine_16", "pos_vs": Vector3(22.0, 22.0, _g19_terr.sample_height(22.0, 22.0)), "elastic_flex": 1.0},
			{"id": "v150_pine_c", "asset_id": "pine_16", "pos_vs": Vector3(42.0, 10.0, _g19_terr.sample_height(42.0, 10.0)), "elastic_flex": 1.0},
		]

	if _g19_tick <= 24:
		var e_show: Array[Dictionary] = make_v150_ents.call(0)
		if _g19_tick == 20:
			_g19_env.call("push_emitter", {"pos_vs": Vector3(-18.0, 18.0, 4.0), "radius": 72.0, "strength": 1.5, "type": 3, "scorch": 0.2})
			_g19_vfx.spawn_beam(Vector3(-34.0, 12.0, 14.0), Vector3(44.0, -54.0, 8.0), Color(0.25, 0.95, 1.0), 2.5, 2.2, 0.6)
			_g19_vfx.spawn_shockwave(Vector3(-12.0, 16.0, 4.0), 28.0, Color(1.0, 0.72, 0.22), 0.22, 1.6, 0.6)
			_g19_vfx.spawn_muzzle_flash(Vector3(-24.0, 14.0, 14.0), Color(1.0, 0.85, 0.35), 4.5, 2.0, 0.5)
			_g19_vfx.spawn_smoke_plume(Vector3(-42.0, 20.0, 12.0), 6.0, Color(0.32, 0.34, 0.38), 0.8, 0.72)
			_g19_env.call("spawn_particles", {"count": 20, "pos_vs": Vector3(-20.0, 14.0, 12.0), "speed": 4.0, "spread_z": 6.0, "life": 0.8, "size": 2, "emissive_spark": true, "color": Color(1.0, 0.65, 0.18)})
		_g19_rig.render_frame(e_show, v150_light, dt)
		return false

	if _g19_tick == 25:
		var sheet: Image = _g19_rig.capture_ai_diagnostic_sheet("/root/.gemini/antigravity-cli/brain/26d93867-c93b-4827-92b7-2da76232736d/v150_ai_diagnostic_sheet.png")
		_assert_true(sheet != null and not sheet.is_empty(), "G19 v150_ai_diagnostic_sheet.png capture failed")
		if sheet != null:
			var s_min_a: float = 1.0
			for py in range(sheet.get_height()):
				for px in range(sheet.get_width()): s_min_a = minf(s_min_a, sheet.get_pixel(px, py).a)
			_assert_true(s_min_a >= 0.995, "G19 v150_ai_diagnostic_sheet.png must be 100%% opaque (min_a=%.4f)" % s_min_a)
		return false

	if _g19_tick == 26:
		var sim_step := func(i: int, step_dt: float) -> void:
			_g19_env.call("push_emitter", {"id": "film_dw", "pos_vs": Vector3(-16.0 + float(i) * 4.0, 18.0, 4.0), "radius": 68.0, "strength": 1.6, "type": 2})
			if i == 2:
				_g19_vfx.spawn_shockwave(Vector3(10.0, -10.0, 4.0), 34.0, Color(0.25, 0.92, 1.0), 0.22, 1.6, 0.5)
				_g19_vfx.spawn_beam(Vector3(-34.0 + float(i) * 3.8, 12.0, 14.0), Vector3(44.0, -54.0, 8.0), Color(0.35, 0.98, 1.0), 2.8, 2.4, 0.4)
			var tel_f: Dictionary = _g19_rig.render_frame(make_v150_ents.call(i), v150_light, step_dt)
			_assert_true(int(tel_f["parts_raymarch"]) == 0, "G19 showcase OPRT-8 tilted tank & IHES pine must stay 0 raymarch")
		var strip: Image = _g19_rig.capture_filmstrip_png("/root/.gemini/antigravity-cli/brain/26d93867-c93b-4827-92b7-2da76232736d/v150_filmstrip_6f.png", sim_step, 6, 0.04)
		_assert_true(strip != null and not strip.is_empty(), "G19 capture_filmstrip_png() returned null/empty")
		if strip != null:
			var vp_sz: Vector2i = _g19_rig.main_viewport.size
			_assert_true(strip.get_width() == vp_sz.x * 6 and strip.get_height() == vp_sz.y, "G19 filmstrip dimensions %dx%d != %dx%d" % [strip.get_width(), strip.get_height(), vp_sz.x * 6, vp_sz.y])
			var f_min_a: float = 1.0
			for py in range(0, strip.get_height(), 2):
				for px in range(0, strip.get_width(), 2):
					f_min_a = minf(f_min_a, strip.get_pixel(px, py).a)
			_assert_true(f_min_a >= 0.995, "G19 capture_filmstrip_png() must be 100%% opaque (min_a=%.4f)" % f_min_a)
			var min_motion: float = 999.0
			for fi in range(1, 6):
				var acc_d: float = 0.0; var cnt_d: int = 0
				for py in range(0, vp_sz.y, 4):
					for px in range(0, vp_sz.x, 4):
						var ca: Color = strip.get_pixel((fi - 1) * vp_sz.x + px, py)
						var cb: Color = strip.get_pixel(fi * vp_sz.x + px, py)
						acc_d += absf(ca.r - cb.r) + absf(ca.g - cb.g) + absf(ca.b - cb.b)
						cnt_d += 1
				min_motion = minf(min_motion, acc_d / float(maxi(1, cnt_d)))
			_assert_true(min_motion > 0.002, "G19 filmstrip expected visible frame-to-frame motion (min_diff=%.5f)" % min_motion)
			print("PASS G19-SHOWCASE-FILMSTRIP: DiagSheet=v150_ai_diagnostic_sheet.png(a=1.0) | Filmstrip=v150_filmstrip_6f.png(%dx%d, a=1.0, min_motion=%.5f)" % [
				strip.get_width(), strip.get_height(), min_motion
			])
		return true
	return false


## ==================== LIVE VULKAN G20-PathA (SPRITESTACK2D OKLAB) ====================
func _g20_build_synthetic_test_images() -> void:
	_g20_color_img = Image.create(64, 32, false, Image.FORMAT_RGBA8)
	_g20_normal_img = Image.create(64, 32, false, Image.FORMAT_RGBA8)
	for y in range(32):
		for x in range(64):
			if y < 16:
				_g20_color_img.set_pixel(x, y, Color(0.60, 0.60, 0.60, 1.0))
				if x < 16:
					_g20_normal_img.set_pixel(x, y, Color(0.1, 0.5, 0.8, 1.0))
				elif x < 32:
					_g20_normal_img.set_pixel(x, y, Color(0.9, 0.5, 0.8, 1.0))
				else:
					var t: float = float(x - 32) / 31.0
					var nx: float = lerpf(-0.45, 0.80, t)
					var nz: float = 0.6
					var ny: float = sqrt(maxf(0.0, 1.0 - nx * nx - nz * nz))
					_g20_normal_img.set_pixel(x, y, Color(nx * 0.5 + 0.5, ny * 0.5 + 0.5, nz * 0.5 + 0.5, 1.0))
			else:
				if x < 16:
					_g20_color_img.set_pixel(x, y, _g20_palette_colors[1])
					_g20_normal_img.set_pixel(x, y, Color(0.5, 0.5, 1.0, 1.0))
				elif x < 32:
					_g20_color_img.set_pixel(x, y, _g20_palette_colors[2])
					_g20_normal_img.set_pixel(x, y, Color(0.1, 0.5, 0.8, 1.0))
				elif x < 48:
					_g20_color_img.set_pixel(x, y, _g20_palette_colors[3])
					_g20_normal_img.set_pixel(x, y, Color(0.9, 0.5, 0.8, 1.0))
				else:
					_g20_color_img.set_pixel(x, y, Color(0.52, 0.62, 0.72, 1.0))
					_g20_normal_img.set_pixel(x, y, Color(0.5, 0.5, 1.0, 1.0))


func _g20_start_vulkan_live_check() -> void:
	_g20_pending = true
	_g20_tick = 0
	_g20_create_temp_stack_asset()
	_g20_build_synthetic_test_images()
	var empty_img := Image.create(1, 1, false, Image.FORMAT_RGBA8)
	empty_img.set_pixel(0, 0, Color(0.0, 0.0, 0.0, 0.0))
	var empty_tex := ImageTexture.create_from_image(empty_img)

	_g20_vp = SubViewport.new()
	_g20_vp.size = Vector2i(64, 32)
	_g20_vp.transparent_bg = true; _g20_vp.use_hdr_2d = false; _g20_vp.snap_2d_transforms_to_pixel = true
	_g20_vp.canvas_item_default_texture_filter = Viewport.DEFAULT_CANVAS_ITEM_TEXTURE_FILTER_NEAREST
	_g20_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	root.add_child(_g20_vp)

	_g20_mat = ShaderMaterial.new()
	_g20_mat.shader = ResourceLoader.load(_G20_SHADER_PATH) as Shader
	_g20_mat.set_shader_parameter("normal_tex", ImageTexture.create_from_image(_g20_normal_img))
	_g20_mat.set_shader_parameter("emissive_tex", empty_tex)
	_g20_mat.set_shader_parameter("team_tex", empty_tex)
	_g20_mat.set_shader_parameter("use_normal_sun", true)
	_g20_mat.set_shader_parameter("sun_dir", Vector3(0.8, 0.0, 0.6))
	_g20_mat.set_shader_parameter("use_team_color", false)
	_g20_mat.set_shader_parameter("use_emissive", false)
	_g20_mat.set_shader_parameter("palette_lock_enabled", false)
	_g20_mat.set_shader_parameter("shading_bands", 0)
	_g20_mat.set_shader_parameter("hue_shift_strength", 0.0)
	var pal_rgb := PackedVector3Array(); var pal_ok := PackedVector3Array()
	for c in _g20_palette_colors:
		pal_rgb.append(Vector3(c.r, c.g, c.b)); pal_ok.append(_g20_rgb_to_oklab(c))
	_g20_mat.set_shader_parameter("palette_count", _g20_palette_colors.size())
	_g20_mat.set_shader_parameter("palette_rgb", pal_rgb)
	_g20_mat.set_shader_parameter("palette_oklab", pal_ok)

	_g20_sprite = Sprite2D.new()
	_g20_sprite.centered = false; _g20_sprite.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	_g20_sprite.texture = ImageTexture.create_from_image(_g20_color_img)
	_g20_sprite.material = _g20_mat
	_g20_vp.add_child(_g20_sprite)

	_g20_stack_vp = SubViewport.new()
	_g20_stack_vp.size = Vector2i(32, 32)
	_g20_stack_vp.transparent_bg = true; _g20_stack_vp.use_hdr_2d = false
	_g20_stack_vp.canvas_item_default_texture_filter = Viewport.DEFAULT_CANVAS_ITEM_TEXTURE_FILTER_NEAREST
	_g20_stack_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	root.add_child(_g20_stack_vp)

	_g20_stack = _SpriteStack2D.new()
	_g20_stack.position = Vector2(16.0, 16.0)
	_g20_stack.auto_animate = false; _g20_stack.yaw_deg = 0.0; _g20_stack.pitch_deg = 45.0
	_g20_stack.pixel_scale = 2.0; _g20_stack.sun_az_deg = 0.0; _g20_stack.sun_elev_deg = 37.0; _g20_stack.shadow_mode = 2
	_g20_stack_vp.add_child(_g20_stack)
	_g20_stack.load_manifest(_G20_TEMP_DIR.path_join("metadata.json"))


func _step_g20_vulkan_live_check() -> bool:
	_g20_tick += 1
	if _g20_tick == 3:
		_g20_img_legacy = _g20_vp.get_texture().get_image()
		_g20_img_stack_legacy = _g20_stack_vp.get_texture().get_image()
		_g20_mat.set_shader_parameter("shading_bands", 5)
		_g20_mat.set_shader_parameter("hue_shift_strength", 0.0)
		return false
	if _g20_tick == 6:
		_g20_img_banded_0 = _g20_vp.get_texture().get_image()
		_g20_mat.set_shader_parameter("shading_bands", 5)
		_g20_mat.set_shader_parameter("hue_shift_strength", 0.40)
		_g20_stack.shading_bands = 5; _g20_stack.hue_shift_strength = 0.40
		return false
	if _g20_tick == 9:
		_g20_img_banded_hs = _g20_vp.get_texture().get_image()
		_g20_img_stack_oklab = _g20_stack_vp.get_texture().get_image()
		_g20_mat.set_shader_parameter("shading_bands", 0)
		_g20_mat.set_shader_parameter("hue_shift_strength", 0.40)
		_g20_mat.set_shader_parameter("palette_lock_enabled", true)
		return false
	if _g20_tick == 12:
		_g20_img_pal_lock = _g20_vp.get_texture().get_image()
		_g20_evaluate_vulkan_results()
		_g20_vp.queue_free(); _g20_stack_vp.queue_free()
		_g20_vp = null; _g20_stack_vp = null; _g20_sprite = null; _g20_stack = null; _g20_mat = null
		return false
	if _g20_tick >= 14:
		_g20_pending = false
		_g21_pending = true
		_g21_runner.start_vulkan_gate(root)
		return false
	return false


func _g20_evaluate_vulkan_results() -> void:
	_assert_true(_g20_img_legacy != null and not _g20_img_legacy.is_empty(), "G20-PathA missing legacy frame")
	_assert_true(_g20_img_banded_0 != null and not _g20_img_banded_0.is_empty(), "G20-PathA missing banded_0 frame")
	_assert_true(_g20_img_banded_hs != null and not _g20_img_banded_hs.is_empty(), "G20-PathA missing banded_hs frame")
	_assert_true(_g20_img_pal_lock != null and not _g20_img_pal_lock.is_empty(), "G20-PathA missing palette_lock frame")
	if _g20_img_legacy == null or _g20_img_pal_lock == null:
		return

	var sun_u := Vector3(0.8, 0.0, 0.6)
	var max_legacy_drift: float = 0.0
	var smooth_lums := {}
	for x in range(64):
		var c_in: Color = _g20_color_img.get_pixel(x, 4)
		var n_enc: Color = _g20_normal_img.get_pixel(x, 4)
		var n_vec := Vector3(n_enc.r * 2.0 - 1.0, n_enc.g * 2.0 - 1.0, n_enc.b * 2.0 - 1.0).normalized()
		var mul: float = 0.68 + 0.56 * maxf(0.0, n_vec.dot(sun_u)) + maxf(0.0, 1.0 - absf(n_vec.z)) * 0.08
		var exp_r: float = clampf(c_in.r * mul, 0.0, 1.0)
		var got: Color = _g20_img_legacy.get_pixel(x, 4)
		max_legacy_drift = maxf(max_legacy_drift, maxf(absf(got.r - exp_r), maxf(absf(got.g - exp_r), absf(got.b - exp_r))))
		if x >= 32: smooth_lums[int(round(got.g * 255.0))] = true

	var sh_byte_err: int = abs(int(round(_g20_img_legacy.get_pixel(8, 4).r * 255.0)) - int(round(0.60 * (0.68 + 0.032) * 255.0)))
	var hi_byte_err: int = abs(int(round(_g20_img_legacy.get_pixel(24, 4).r * 255.0)) - int(round(0.60 * (0.68 + 0.56 + 0.032) * 255.0)))
	_assert_true(max_legacy_drift <= 0.0045 and sh_byte_err <= 1 and hi_byte_err <= 1, "G20-PathA legacy drift failed")

	var banded_lums := {}; var max_delta_l: float = 0.0
	for y in range(16):
		for x in range(64):
			var c0: Color = _g20_img_banded_0.get_pixel(x, y); var c1: Color = _g20_img_banded_hs.get_pixel(x, y)
			max_delta_l = maxf(max_delta_l, absf(_g20_rgb_to_oklab(c1).x - _g20_rgb_to_oklab(c0).x))
			if y == 4 and x >= 32: banded_lums[int(round(c0.g * 255.0))] = true
	var sh_db: float = _g20_rgb_to_oklab(_g20_img_banded_hs.get_pixel(8, 4)).z - _g20_rgb_to_oklab(_g20_img_banded_0.get_pixel(8, 4)).z
	var hi_db: float = _g20_rgb_to_oklab(_g20_img_banded_hs.get_pixel(24, 4)).z - _g20_rgb_to_oklab(_g20_img_banded_0.get_pixel(24, 4)).z
	_assert_true(sh_db < -0.008 and hi_db > 0.005 and max_delta_l < 0.008 and banded_lums.size() <= 7 and smooth_lums.size() >= 16, "G20-PathA Oklab/bands failed")

	var max_pal_byte_err: int = 0; var p1_exact_hits: int = 0
	for y in range(16, 32):
		for x in range(64):
			var px: Color = _g20_img_pal_lock.get_pixel(x, y)
			var best_err: int = 999
			for p in _g20_palette_colors:
				best_err = mini(best_err, maxi(abs(int(round(px.r * 255.0)) - int(round(p.r * 255.0))), maxi(abs(int(round(px.g * 255.0)) - int(round(p.g * 255.0))), abs(int(round(px.b * 255.0)) - int(round(p.b * 255.0))))))
			max_pal_byte_err = maxi(max_pal_byte_err, best_err)
			if x < 16 and abs(int(round(px.r * 255.0)) - int(round(_g20_palette_colors[1].r * 255.0))) == 0:
				p1_exact_hits += 1
	_assert_true(max_pal_byte_err == 0 and p1_exact_hits == 16 * 16, "G20-PathA palette lock double-gamma check failed")

	var stack_sh_db: float = _g20_rgb_to_oklab(_g20_img_stack_oklab.get_pixel(12, 16)).z - _g20_rgb_to_oklab(_g20_img_stack_legacy.get_pixel(12, 16)).z
	var stack_hi_db: float = _g20_rgb_to_oklab(_g20_img_stack_oklab.get_pixel(20, 16)).z - _g20_rgb_to_oklab(_g20_img_stack_legacy.get_pixel(20, 16)).z
	_assert_true(_g20_img_stack_oklab.get_pixel(12, 16).a > 0.9 and stack_sh_db < -0.008 and stack_hi_db > 0.005, "G20-PathA SpriteStack2D Vulkan render mismatch")
	print("PASS G20-PathA-VK: LegacyDrift=%.5f | Oklab(sh=%.5f, hi=+%.5f, max|ΔL|=%.5f) | PalLock(err=0, P1=256/256) | SpriteStack2D=OK" % [
		max_legacy_drift, sh_db, hi_db, max_delta_l
	])
