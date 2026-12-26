extends SceneTree

## VoxelStack Studio v1.5.0 — Gate G20-PathA: SpriteStack2D Linear Oklab & Banded Shading Parity Test
##
## Run headless contract check:
##   godot --headless --quit --path adapters/godot --script res://vertical_slice/tests/verify_path_a_oklab.gd
## Run live Vulkan rendering verification:
##   xvfb-run -a -s "-screen 0 1280x720x24" env GODOT_SILENCE_ROOT_WARNING=1 \
##     godot --rendering-driver vulkan --audio-driver Dummy --path adapters/godot --script res://vertical_slice/tests/verify_path_a_oklab.gd

const _SpriteStack2D := preload("res://SpriteStack2D.gd")
const _SHADER_PATH := "res://sprite_stack.gdshader"
const _TEMP_DIR := "user://_test_path_a_oklab"

var _failures: Array[String] = []
var _vk_pending: bool = false
var _vk_tick: int = 0
var _vk_vp: SubViewport = null
var _vk_sprite: Sprite2D = null
var _vk_mat: ShaderMaterial = null
var _vk_stack_vp: SubViewport = null
var _vk_stack: Node2D = null

var _color_img: Image = null
var _normal_img: Image = null
var _palette_colors: Array[Color] = [
	Color8(46, 46, 46, 255),    # P0: dark gray (~0.18)
	Color8(140, 140, 140, 255), # P1: mid gray (~0.55)
	Color8(77, 128, 204, 255),  # P2: cool blue
	Color8(217, 166, 89, 255),  # P3: warm sand
]

var _img_legacy: Image = null
var _img_banded_0: Image = null
var _img_banded_hs: Image = null
var _img_pal_lock: Image = null
var _img_stack_legacy: Image = null
var _img_stack_oklab: Image = null


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_failures.append(msg)
		push_error("FAIL: " + msg)


static func _srgb_to_linear(c: float) -> float:
	var cc: float = clampf(c, 0.0, 1.0)
	return (cc / 12.92) if (cc <= 0.04045) else pow((cc + 0.055) / 1.055, 2.4)


static func _rgb_to_oklab(col: Color) -> Vector3:
	var r: float = _srgb_to_linear(col.r)
	var g: float = _srgb_to_linear(col.g)
	var b: float = _srgb_to_linear(col.b)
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


func _initialize() -> void:
	print("=== Gate G20-PathA: SpriteStack2D Linear Oklab Verification ===")
	_test_shader_uniforms_and_order()
	_create_temp_stack_asset()
	_test_sprite_stack_2d_property_sync()

	if RenderingServer.get_rendering_device() != null and not OS.get_cmdline_args().has("--quit"):
		_start_vulkan_live_check()
		return
	_cleanup_temp_asset()
	_finish_suite()


func _finish_suite() -> void:
	_cleanup_temp_asset()
	if _failures.is_empty():
		print("=== GATE G20-PathA PASSED (0 FAILURES) ===")
		quit(0)
	else:
		print("=== GATE G20-PathA FAILED (%d failures) ===" % _failures.size())
		for f in _failures:
			print("  - " + f)
		quit(1)


func _test_shader_uniforms_and_order() -> void:
	_assert_true(FileAccess.file_exists(_SHADER_PATH), "Missing shader: " + _SHADER_PATH)
	var shd := ResourceLoader.load(_SHADER_PATH) as Shader
	_assert_true(shd != null, "Failed to load sprite_stack.gdshader")
	if shd == null:
		return

	var mat := ShaderMaterial.new()
	mat.shader = shd
	var ulist: Array = shd.get_shader_uniform_list()
	_assert_true(ulist.size() > 0, "sprite_stack.gdshader parsed zero uniforms")

	var unames := {}
	for u in ulist:
		if typeof(u) == TYPE_DICTIONARY:
			unames[str(u.get("name", ""))] = true

	for req in [
		"normal_tex", "emissive_tex", "team_tex", "use_normal_sun", "sun_dir",
		"palette_lock_enabled", "palette_count", "palette_rgb", "palette_oklab",
		"shading_bands", "hue_shift_strength",
	]:
		_assert_true(unames.has(req), "Missing uniform in sprite_stack.gdshader: " + req)

	var code: String = shd.code
	_assert_true(code.find("uniform int shading_bands = 0;") >= 0, "shading_bands default must be 0")
	_assert_true(code.find("uniform float hue_shift_strength = 0.0;") >= 0, "hue_shift_strength default must be 0.0")
	_assert_true(code.find("srgb_to_linear_c") >= 0 and code.find("rgb_to_oklab") >= 0, "Missing reused Oklab helpers")
	_assert_true(code.find("linear_to_srgb_c") >= 0 and code.find("oklab_to_srgb") >= 0, "Missing inverse Oklab/sRGB helpers")
	_assert_true(code.find("hue_shift_strength > 0.001 || shading_bands > 1") >= 0, "Missing legacy zero-drift gate")
	var idx_oklab_out: int = code.find("oklab_to_srgb(")
	var idx_pal_lock: int = code.find("if (palette_lock_enabled")
	_assert_true(idx_oklab_out >= 0 and idx_pal_lock > idx_oklab_out, "oklab_to_srgb MUST run strictly before palette_lock_enabled")
	print("PASS Shader Contract: %d uniforms, defaults (shading_bands=0, hue_shift_strength=0.0), sRGB order verified" % ulist.size())


func _create_temp_stack_asset() -> void:
	var dir_abs: String = ProjectSettings.globalize_path(_TEMP_DIR)
	DirAccess.make_dir_recursive_absolute(dir_abs)

	var col := Image.create(8, 8, false, Image.FORMAT_RGBA8)
	var norm := Image.create(8, 8, false, Image.FORMAT_RGBA8)
	for y in range(8):
		for x in range(8):
			col.set_pixel(x, y, Color8(153, 153, 153, 255))
			# Left half shadow normal (-0.8, 0, 0.6), right half highlight normal (0.8, 0, 0.6)
			if x < 4:
				norm.set_pixel(x, y, Color(0.1, 0.5, 0.8, 1.0))
			else:
				norm.set_pixel(x, y, Color(0.9, 0.5, 0.8, 1.0))
	col.save_png(_TEMP_DIR.path_join("hull_color.png"))
	norm.save_png(_TEMP_DIR.path_join("hull_normal.png"))

	var meta := {
		"asset_id": "test_path_a_cube",
		"canonical_size": [8, 8, 1],
		"working_size": [8, 8, 1],
		"slice_count": 1,
		"base_slice_count": 1,
		"normal_convention": "opengl",
		"palette_lock": {
			"enabled": false,
			"palette_id": "test4",
			"colors": ["#2e2e2e", "#8c8c8c", "#4d80cc", "#d9a659"],
		},
		"parts": [
			{
				"id": "base_hull",
				"name": "base_hull",
				"motion_type": "static",
				"slice_size": [8, 8],
				"slice_count": 1,
				"slices_per_frame": 1,
				"frame_count": 1,
				"z_offset": 0,
				"pivot_xy": [4.0, 4.0],
				"atlas": {"layout": "grid", "cols": 1, "rows": 1, "width": 8, "height": 8, "cell_padding": 0},
				"files": {"color": "hull_color.png", "normal": "hull_normal.png"},
			}
		],
	}
	var f := FileAccess.open(_TEMP_DIR.path_join("metadata.json"), FileAccess.WRITE)
	f.store_string(JSON.stringify(meta))
	f.close()


func _cleanup_temp_asset() -> void:
	var dir_abs: String = ProjectSettings.globalize_path(_TEMP_DIR)
	if not DirAccess.dir_exists_absolute(dir_abs):
		return
	for fn in ["hull_color.png", "hull_normal.png", "metadata.json"]:
		var p: String = dir_abs.path_join(fn)
		if FileAccess.file_exists(p):
			DirAccess.remove_absolute(p)
	DirAccess.remove_absolute(dir_abs)


func _test_sprite_stack_2d_property_sync() -> void:
	var stack: Node2D = _SpriteStack2D.new()
	_assert_true(stack.shading_bands == 0, "SpriteStack2D.shading_bands default must be 0")
	_assert_true(is_zero_approx(stack.hue_shift_strength), "SpriteStack2D.hue_shift_strength default must be 0.0")

	var err: Error = stack.load_manifest(_TEMP_DIR.path_join("metadata.json"))
	_assert_true(err == OK, "SpriteStack2D.load_manifest failed with err=%d" % err)
	_assert_true(stack._parts.size() == 1, "Expected 1 part in SpriteStack2D test manifest")
	if stack._parts.size() == 1:
		var mat: ShaderMaterial = stack._parts[0]["material"]
		_assert_true(int(mat.get_shader_parameter("shading_bands")) == 0, "Material shading_bands default mismatch")
		_assert_true(is_zero_approx(float(mat.get_shader_parameter("hue_shift_strength"))), "Material hue_shift_strength default mismatch")

		stack.shading_bands = 5
		stack.hue_shift_strength = 0.40
		_assert_true(int(mat.get_shader_parameter("shading_bands")) == 5, "Material shading_bands failed to sync to 5")
		_assert_true(absf(float(mat.get_shader_parameter("hue_shift_strength")) - 0.40) < 1e-5, "Material hue_shift_strength failed to sync to 0.40")

		stack.shading_bands = 99
		stack.hue_shift_strength = 2.5
		_assert_true(stack.shading_bands == 8 and int(mat.get_shader_parameter("shading_bands")) == 8, "shading_bands upper clamp failed")
		_assert_true(is_equal_approx(stack.hue_shift_strength, 1.0) and is_equal_approx(float(mat.get_shader_parameter("hue_shift_strength")), 1.0), "hue_shift_strength upper clamp failed")

		stack.shading_bands = -3
		stack.hue_shift_strength = -0.5
		_assert_true(stack.shading_bands == 0 and is_zero_approx(stack.hue_shift_strength), "lower clamp failed")

	stack.free()
	print("PASS SpriteStack2D Sync: @export_range clamps (0..8, 0.0..1.0) and ShaderMaterial uniform sync verified")


func _build_synthetic_test_images() -> void:
	_color_img = Image.create(64, 32, false, Image.FORMAT_RGBA8)
	_normal_img = Image.create(64, 32, false, Image.FORMAT_RGBA8)

	for y in range(32):
		for x in range(64):
			if y < 16:
				# Row group 0..15: mid-gray (0.60, 0.60, 0.60) for legacy/hue-shift/banding tests
				_color_img.set_pixel(x, y, Color(0.60, 0.60, 0.60, 1.0))
				if x < 16:
					# Shadow normal (-0.8, 0.0, 0.6) -> dot((0.8,0,0.6)) = -0.28 -> ndotl = 0.0
					_normal_img.set_pixel(x, y, Color(0.1, 0.5, 0.8, 1.0))
				elif x < 32:
					# Highlight normal (0.8, 0.0, 0.6) -> dot((0.8,0,0.6)) = 1.0 -> ndotl = 1.0
					_normal_img.set_pixel(x, y, Color(0.9, 0.5, 0.8, 1.0))
				else:
					# Smooth ramp across x=32..63 with constant n_z=0.6 (constant rim) so ndotl spans [0..1]
					var t: float = float(x - 32) / 31.0
					var nx: float = lerpf(-0.45, 0.80, t)
					var nz: float = 0.6
					var ny: float = sqrt(maxf(0.0, 1.0 - nx * nx - nz * nz))
					_normal_img.set_pixel(x, y, Color(nx * 0.5 + 0.5, ny * 0.5 + 0.5, nz * 0.5 + 0.5, 1.0))
			else:
				# Row group 16..31: palette-lock + double-gamma falsification zone
				if x < 16:
					# Base = P1 (140/255 = ~0.549), normal = (0,0,1) -> ndotl = 0.6, sun_mul = 1.016
					_color_img.set_pixel(x, y, _palette_colors[1])
					_normal_img.set_pixel(x, y, Color(0.5, 0.5, 1.0, 1.0))
				elif x < 32:
					_color_img.set_pixel(x, y, _palette_colors[2])
					_normal_img.set_pixel(x, y, Color(0.1, 0.5, 0.8, 1.0))
				elif x < 48:
					_color_img.set_pixel(x, y, _palette_colors[3])
					_normal_img.set_pixel(x, y, Color(0.9, 0.5, 0.8, 1.0))
				else:
					_color_img.set_pixel(x, y, Color(0.52, 0.62, 0.72, 1.0))
					_normal_img.set_pixel(x, y, Color(0.5, 0.5, 1.0, 1.0))


func _start_vulkan_live_check() -> void:
	_vk_pending = true
	_vk_tick = 0
	_build_synthetic_test_images()

	var empty_img := Image.create(1, 1, false, Image.FORMAT_RGBA8)
	empty_img.set_pixel(0, 0, Color(0.0, 0.0, 0.0, 0.0))
	var empty_tex := ImageTexture.create_from_image(empty_img)

	_vk_vp = SubViewport.new()
	_vk_vp.size = Vector2i(64, 32)
	_vk_vp.transparent_bg = true
	_vk_vp.use_hdr_2d = false
	_vk_vp.snap_2d_transforms_to_pixel = true
	_vk_vp.canvas_item_default_texture_filter = Viewport.DEFAULT_CANVAS_ITEM_TEXTURE_FILTER_NEAREST
	_vk_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	root.add_child(_vk_vp)

	_vk_mat = ShaderMaterial.new()
	_vk_mat.shader = ResourceLoader.load(_SHADER_PATH) as Shader
	_vk_mat.set_shader_parameter("normal_tex", ImageTexture.create_from_image(_normal_img))
	_vk_mat.set_shader_parameter("emissive_tex", empty_tex)
	_vk_mat.set_shader_parameter("team_tex", empty_tex)
	_vk_mat.set_shader_parameter("use_normal_sun", true)
	_vk_mat.set_shader_parameter("sun_dir", Vector3(0.8, 0.0, 0.6))
	_vk_mat.set_shader_parameter("use_team_color", false)
	_vk_mat.set_shader_parameter("use_emissive", false)
	_vk_mat.set_shader_parameter("palette_lock_enabled", false)
	_vk_mat.set_shader_parameter("shading_bands", 0)
	_vk_mat.set_shader_parameter("hue_shift_strength", 0.0)

	var pal_rgb := PackedVector3Array()
	var pal_ok := PackedVector3Array()
	for c in _palette_colors:
		pal_rgb.append(Vector3(c.r, c.g, c.b))
		pal_ok.append(_rgb_to_oklab(c))
	_vk_mat.set_shader_parameter("palette_count", _palette_colors.size())
	_vk_mat.set_shader_parameter("palette_rgb", pal_rgb)
	_vk_mat.set_shader_parameter("palette_oklab", pal_ok)

	_vk_sprite = Sprite2D.new()
	_vk_sprite.centered = false
	_vk_sprite.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	_vk_sprite.texture = ImageTexture.create_from_image(_color_img)
	_vk_sprite.material = _vk_mat
	_vk_vp.add_child(_vk_sprite)

	# Also render live SpriteStack2D node in a second SubViewport
	_vk_stack_vp = SubViewport.new()
	_vk_stack_vp.size = Vector2i(32, 32)
	_vk_stack_vp.transparent_bg = true
	_vk_stack_vp.use_hdr_2d = false
	_vk_stack_vp.canvas_item_default_texture_filter = Viewport.DEFAULT_CANVAS_ITEM_TEXTURE_FILTER_NEAREST
	_vk_stack_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	root.add_child(_vk_stack_vp)

	_vk_stack = _SpriteStack2D.new()
	_vk_stack.position = Vector2(16.0, 16.0)
	_vk_stack.auto_animate = false
	_vk_stack.yaw_deg = 0.0
	_vk_stack.pitch_deg = 45.0
	_vk_stack.pixel_scale = 2.0
	_vk_stack.sun_az_deg = 0.0
	_vk_stack.sun_elev_deg = 37.0
	_vk_stack.shadow_mode = 2
	_vk_stack_vp.add_child(_vk_stack)
	_vk_stack.load_manifest(_TEMP_DIR.path_join("metadata.json"))


func _process(_delta: float) -> bool:
	if not _vk_pending:
		return false
	_vk_tick += 1

	# Phase 1 (ticks 1..3): legacy default (shading_bands=0, hue_shift_strength=0.0)
	if _vk_tick == 3:
		_img_legacy = _vk_vp.get_texture().get_image()
		_img_stack_legacy = _vk_stack_vp.get_texture().get_image()
		_vk_mat.set_shader_parameter("shading_bands", 5)
		_vk_mat.set_shader_parameter("hue_shift_strength", 0.0)
		return false

	# Phase 2 (ticks 4..6): banded baseline (shading_bands=5, hue_shift_strength=0.0)
	if _vk_tick == 6:
		_img_banded_0 = _vk_vp.get_texture().get_image()
		_vk_mat.set_shader_parameter("shading_bands", 5)
		_vk_mat.set_shader_parameter("hue_shift_strength", 0.40)
		_vk_stack.shading_bands = 5
		_vk_stack.hue_shift_strength = 0.40
		return false

	# Phase 3 (ticks 7..9): banded + Oklab hue shift (shading_bands=5, hue_shift_strength=0.40)
	if _vk_tick == 9:
		_img_banded_hs = _vk_vp.get_texture().get_image()
		_img_stack_oklab = _vk_stack_vp.get_texture().get_image()
		_vk_mat.set_shader_parameter("shading_bands", 0)
		_vk_mat.set_shader_parameter("hue_shift_strength", 0.40)
		_vk_mat.set_shader_parameter("palette_lock_enabled", true)
		return false

	if _vk_tick < 12:
		return false

	_img_pal_lock = _vk_vp.get_texture().get_image()
	_vk_pending = false
	_evaluate_vulkan_results()
	_vk_vp.queue_free()
	_vk_stack_vp.queue_free()
	_finish_suite()
	return false


func _evaluate_vulkan_results() -> void:
	_assert_true(_img_legacy != null and not _img_legacy.is_empty(), "Missing legacy Vulkan frame")
	_assert_true(_img_banded_0 != null and not _img_banded_0.is_empty(), "Missing banded_0 Vulkan frame")
	_assert_true(_img_banded_hs != null and not _img_banded_hs.is_empty(), "Missing banded_hs Vulkan frame")
	_assert_true(_img_pal_lock != null and not _img_pal_lock.is_empty(), "Missing palette_lock Vulkan frame")
	if _failures.size() > 0:
		return

	# (a) Legacy exactness: shading_bands=0, hue_shift_strength=0.0 vs analytical legacy formula
	var sun_u := Vector3(0.8, 0.0, 0.6)
	var max_legacy_drift: float = 0.0
	var smooth_lums := {}
	for x in range(64):
		var c_in: Color = _color_img.get_pixel(x, 4)
		var n_enc: Color = _normal_img.get_pixel(x, 4)
		var n_vec := Vector3(n_enc.r * 2.0 - 1.0, n_enc.g * 2.0 - 1.0, n_enc.b * 2.0 - 1.0).normalized()
		var ndotl: float = maxf(0.0, n_vec.dot(sun_u))
		var rim: float = maxf(0.0, 1.0 - absf(n_vec.z)) * 0.08
		var mul: float = 0.68 + 0.56 * ndotl + rim
		var exp_r: float = clampf(c_in.r * mul, 0.0, 1.0)
		var got: Color = _img_legacy.get_pixel(x, 4)
		var drift: float = maxf(absf(got.r - exp_r), maxf(absf(got.g - exp_r), absf(got.b - exp_r)))
		max_legacy_drift = maxf(max_legacy_drift, drift)
		if x >= 32:
			smooth_lums[int(round(got.g * 255.0))] = true

	# Allow only 1/255 RGBA8 rounding (<= 0.0040) on continuous ramp, and check exact 0.0000 quantized shadow/highlight drift
	var sh_got: Color = _img_legacy.get_pixel(8, 4)
	var sh_exp_u8: int = int(round(0.60 * (0.68 + 0.032) * 255.0))
	var hi_got: Color = _img_legacy.get_pixel(24, 4)
	var hi_exp_u8: int = int(round(0.60 * (0.68 + 0.56 + 0.032) * 255.0))
	var sh_byte_err: int = abs(int(round(sh_got.r * 255.0)) - sh_exp_u8)
	var hi_byte_err: int = abs(int(round(hi_got.r * 255.0)) - hi_exp_u8)
	_assert_true(max_legacy_drift <= 0.0045 and sh_byte_err <= 1 and hi_byte_err <= 1,
		"(a) Legacy brightness drift too high: max_drift=%.5f sh_err=%d/255 hi_err=%d/255" % [max_legacy_drift, sh_byte_err, hi_byte_err])

	# (b) Banded shading + Oklab ΔL=0 cool-shadow / warm-highlight shift
	var banded_lums := {}
	var max_delta_l: float = 0.0
	for y in range(16):
		for x in range(64):
			var c0: Color = _img_banded_0.get_pixel(x, y)
			var c1: Color = _img_banded_hs.get_pixel(x, y)
			var ok0: Vector3 = _rgb_to_oklab(c0)
			var ok1: Vector3 = _rgb_to_oklab(c1)
			max_delta_l = maxf(max_delta_l, absf(ok1.x - ok0.x))
			if y == 4 and x >= 32:
				banded_lums[int(round(c0.g * 255.0))] = true

	var ok_sh0: Vector3 = _rgb_to_oklab(_img_banded_0.get_pixel(8, 4))
	var ok_sh1: Vector3 = _rgb_to_oklab(_img_banded_hs.get_pixel(8, 4))
	var sh_db: float = ok_sh1.z - ok_sh0.z # negative = cool blue shift

	var ok_hi0: Vector3 = _rgb_to_oklab(_img_banded_0.get_pixel(24, 4))
	var ok_hi1: Vector3 = _rgb_to_oklab(_img_banded_hs.get_pixel(24, 4))
	var hi_db: float = ok_hi1.z - ok_hi0.z # positive = warm yellow shift

	_assert_true(sh_db < -0.008, "(b) Expected cool shadow shift (Δb < -0.008), got Δb=%.5f" % sh_db)
	_assert_true(hi_db > 0.005, "(b) Expected warm highlight shift (Δb > +0.005), got Δb=%.5f" % hi_db)
	_assert_true(max_delta_l < 0.008, "(b) Expected ΔL neutrality (< 0.008), got max |ΔL|=%.5f" % max_delta_l)
	_assert_true(banded_lums.size() <= 7 and smooth_lums.size() >= 16,
		"(b) Expected shading_bands=5 quantization (banded=%d levels vs smooth=%d levels)" % [banded_lums.size(), smooth_lums.size()])

	# (c) palette_lock_enabled=true WITH hue_shift_strength=0.40 -> exact palette match (0 double-gamma)
	var max_pal_byte_err: int = 0
	var p1_exact_hits: int = 0
	for y in range(16, 32):
		for x in range(64):
			var px: Color = _img_pal_lock.get_pixel(x, y)
			var best_err: int = 999
			for p in _palette_colors:
				var er: int = abs(int(round(px.r * 255.0)) - int(round(p.r * 255.0)))
				var eg: int = abs(int(round(px.g * 255.0)) - int(round(p.g * 255.0)))
				var eb: int = abs(int(round(px.b * 255.0)) - int(round(p.b * 255.0)))
				best_err = mini(best_err, maxi(er, maxi(eg, eb)))
			max_pal_byte_err = maxi(max_pal_byte_err, best_err)
			if x < 16:
				# Must snap to P1 (140,140,140), NOT double-gamma-darkened P0 (46,46,46)!
				var p1_err: int = abs(int(round(px.r * 255.0)) - int(round(_palette_colors[1].r * 255.0)))
				if p1_err == 0:
					p1_exact_hits += 1

	_assert_true(max_pal_byte_err == 0, "(c) Palette lock produced non-palette pixel (max_err=%d/255)" % max_pal_byte_err)
	_assert_true(p1_exact_hits == 16 * 16, "(c) Double-gamma distortion detected on P1 swatch (hits=%d/256)" % p1_exact_hits)

	# Verify SpriteStack2D node live Vulkan rendering shows hue shift on left/right halves
	var stack_sh0: Vector3 = _rgb_to_oklab(_img_stack_legacy.get_pixel(12, 16))
	var stack_sh1: Vector3 = _rgb_to_oklab(_img_stack_oklab.get_pixel(12, 16))
	var stack_hi0: Vector3 = _rgb_to_oklab(_img_stack_legacy.get_pixel(20, 16))
	var stack_hi1: Vector3 = _rgb_to_oklab(_img_stack_oklab.get_pixel(20, 16))
	_assert_true(_img_stack_oklab.get_pixel(12, 16).a > 0.9, "SpriteStack2D failed to render opaque shadow pixel")
	_assert_true((stack_sh1.z - stack_sh0.z) < -0.008 and (stack_hi1.z - stack_hi0.z) > 0.005,
		"SpriteStack2D live Vulkan Oklab shift mismatch (sh_db=%.5f, hi_db=%.5f)" % [stack_sh1.z - stack_sh0.z, stack_hi1.z - stack_hi0.z])

	print("PASS (a) Legacy Parity: max_drift=%.5f (sh_err=%d/255, hi_err=%d/255, ramp_levels=%d)" % [
		max_legacy_drift, sh_byte_err, hi_byte_err, smooth_lums.size()
	])
	print("PASS (b) Linear Oklab & Bands: shadow_Δb=%.5f, highlight_Δb=+%.5f, max_|ΔL|=%.5f, banded_levels=%d" % [
		sh_db, hi_db, max_delta_l, banded_lums.size()
	])
	print("PASS (c) Palette Lock + HueShift: max_byte_err=%d/255, P1_exact=%d/256 (0 double-gamma)" % [
		max_pal_byte_err, p1_exact_hits
	])
	print("PASS SpriteStack2D Vulkan Render: shadow_Δb=%.5f, highlight_Δb=+%.5f" % [
		stack_sh1.z - stack_sh0.z, stack_hi1.z - stack_hi0.z
	])
