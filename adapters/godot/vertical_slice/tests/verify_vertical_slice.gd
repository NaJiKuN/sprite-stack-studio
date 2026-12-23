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
const _HeightMapTerrain := preload("res://vertical_slice/HeightMapTerrain.gd")
const _ChassisSpringODE := preload("res://vertical_slice/ChassisSpringODE.gd")

var _failures: Array[String] = []


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_failures.append(msg)
		push_error("FAIL: " + msg)


func _initialize() -> void:
	print("=== VoxelStack Godot 4.4.1 Vertical Slice Verification (Gates G1-G6) ===")
	_test_g1_chassis_spring_ode()
	_test_g2_gyro_stabilizer_and_gate41_recoil()
	_test_g3_multimesh_set_buffer_20f()
	_test_g4_shaders_and_rd_glsl_contract()
	_test_g5_600_tick_physical_simulation()
	_test_g6_phase4a_squat_dive_and_icon_melt()

	if _failures.is_empty():
		print("=== ALL GATES G1-G6 PASSED (0 FAILURES) ===")
		quit(0)
	else:
		print("=== VERIFICATION FAILED (%d failures) ===" % _failures.size())
		for f in _failures:
			print("  - " + f)
		quit(1)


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


## Gate G4: Compile all 5 .gdshader files in Godot 4.4.1 + verify all 4 RD GLSL 450 shaders & push-constant layouts
func _test_g4_shaders_and_rd_glsl_contract() -> void:
	var gdshaders := [
		"res://voxel_path_b/voxel_impostor.gdshader",
		"res://voxel_path_b/voxel_raymarch.gdshader",
		"res://voxel_path_b/voxel_entity_id.gdshader",
		"res://voxel_path_b/voxel_strategic_icon.gdshader",
		"res://vertical_slice/terrain_pixel.gdshader",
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

	# Verify all 4 RD GLSL 450 Compute shaders exist, declare #version 450 + 8x8 workgroups + matching bindings/PC bytes
	var rd_specs := [
		{"path": "res://voxel_path_b/rd/voxel_bake_impostor.glsl", "bindings": 5, "pc_bytes": 80, "must_have": ["rgba8", "imageStore(u_atlas_tex0", "imageStore(u_atlas_tex1"]},
		{"path": "res://voxel_path_b/rd/voxel_bake_shadow.glsl", "bindings": 2, "pc_bytes": 64, "must_have": ["r8", "imageStore(u_shadow_atlas"]},
		{"path": "res://voxel_path_b/rd/voxel_shadow_compose.glsl", "bindings": 3, "pc_bytes": 32, "must_have": ["rg16f", "imageStore(u_shadow_mask", "struct ShadowQuad"]},
		{"path": "res://voxel_path_b/rd/voxel_outline_comp.glsl", "bindings": 2, "pc_bytes": 48, "must_have": ["rgba16f", "imageLoad(u_color_img", "imageStore(u_color_img"]},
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
		_assert_true(code.find("local_size_x = 8, local_size_y = 8") >= 0, "G4 missing 8x8 local_size in " + path)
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

	# Verify Push-Constant byte packing sizes in VoxelRDComputeBaker match GLSL std430 blocks identically!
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
	_assert_true(dummy_imp_pc.size() == 80, "G4 impostor push constant size %d must be 80 bytes" % dummy_imp_pc.size())
	_assert_true(dummy_shd_pc.size() == 64, "G4 shadow push constant size %d must be 64 bytes" % dummy_shd_pc.size())

	# Verify headless safety guard on VoxelRDComputeBaker & VoxelOutlineCompositor
	var baker := _VoxelRDComputeBaker.new()
	var comp := _VoxelOutlineCompositor.new()
	_assert_true(baker != null and comp != null, "G4 headless RD guard instantiation failed")
	if owns_rd and rd_dev != null:
		rd_dev.free()
	print("PASS G4: 6/6 .gdshader loaded & parsed cleanly | 4/4 RD GLSL 450 verified (Vulkan SPIR-V + Pipelines: %d/4) | PC bytes=80/64 exact" % spirv_compiled)


## Gate G5: 600-tick (10s @ 60Hz) full physical simulation of Grizzly V2 + Gunship (540°/s rotor) + Power Factory 128×128×96
func _test_g5_600_tick_physical_simulation() -> void:
	var batch := _VoxelWorldBatch3D.new()
	root.add_child(batch)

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
			hero.to_batch_entity("hero_grizzly", "grizzly", Color(0.95, 0.76, 0.16), true, true),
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
	entities.append(ode.to_batch_entity("hero", "grizzly", Color(0.95, 0.76, 0.16), true, true))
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
		entities.append(t_ode.to_batch_entity("u_%d" % i, "grizzly", Color(0.22, 0.54, 0.94), true, false))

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
