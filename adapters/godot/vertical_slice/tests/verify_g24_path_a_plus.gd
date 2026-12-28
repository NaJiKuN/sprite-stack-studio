@tool
extends RefCounted

## VoxelStack Studio v1.5.5 — Gate G24 Path A+ Kinetics, Shader Features & Angle Cache Verification
## G24-PATH-A-PLUS (Headless + Live Vulkan).

const _SpriteStack2D := preload("res://SpriteStack2D.gd")
const _SpriteStackAngleCache2D := preload("res://SpriteStackAngleCache2D.gd")

const TEMP_DIR := "user://_test_g24_path_a_plus"

var _assert_fn: Callable = Callable()
var _root_node: Node = null
var _root_vp: Viewport = null

var _vk_tick: int = 0
var _vk_holder: Control = null
var _vk_stack: Node2D = null
var _vk_cache: Node2D = null
var _vk_sprite: Sprite2D = null
var _vk_baseline_orphans: int = 0


func _assert_true(cond: bool, msg: String) -> void:
	if _assert_fn.is_valid():
		_assert_fn.call(cond, msg)


static func _rm_dir_recursive(abs_dir: String) -> void:
	if not DirAccess.dir_exists_absolute(abs_dir):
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


static func _cleanup_temp_dir() -> void:
	_rm_dir_recursive(ProjectSettings.globalize_path(TEMP_DIR))


static func _make_dummy_palette_rows_tex() -> ImageTexture:
	var img := Image.create(4, 2, false, Image.FORMAT_RGBA8)
	img.set_pixel(0, 0, Color(0.5, 0.5, 0.5, 1.0))
	img.set_pixel(1, 0, Color(0.2, 0.6, 0.9, 1.0))
	img.set_pixel(2, 0, Color(0.8, 0.3, 0.2, 1.0))
	img.set_pixel(3, 0, Color(0.9, 0.9, 0.2, 1.0))
	img.set_pixel(0, 1, Color(0.7, 0.7, 0.75, 1.0))
	img.set_pixel(1, 1, Color(0.95, 0.35, 0.25, 1.0))
	img.set_pixel(2, 1, Color(0.25, 0.85, 0.45, 1.0))
	img.set_pixel(3, 1, Color(0.35, 0.90, 1.0, 1.0))
	return ImageTexture.create_from_image(img)


func _generate_fixture() -> Dictionary:
	_cleanup_temp_dir()
	var tmp_abs: String = ProjectSettings.globalize_path(TEMP_DIR)
	DirAccess.make_dir_recursive_absolute(tmp_abs)
	var cli_py: String = ProjectSettings.globalize_path("res://").path_join("../../cli.py").simplify_path()
	var out_dir: String = tmp_abs.path_join("grizzly_pa_v155")
	var vsvox_p: String = ProjectSettings.globalize_path("res://vertical_slice/assets/grizzly_v2.vsvox")
	var out_log: Array = []
	var rc: int = OS.execute("python3", [cli_py, "export-path-a", vsvox_p, "--out", out_dir, "--scale2x-sizes", "2"], out_log, true)
	var meta_1x: String = out_dir.path_join("metadata.json")
	var meta_2x: String = out_dir.path_join("sizes/grizzly_v2@2x/metadata.json")
	_assert_true(rc == 0 and FileAccess.file_exists(meta_1x), "G24-PATH-A-PLUS cli export-path-a failed (rc=%d)" % rc)
	_assert_true(FileAccess.file_exists(meta_2x), "G24-PATH-A-PLUS scale2x 2x variant metadata missing: %s" % meta_2x)
	return {"meta_1x": meta_1x, "meta_2x": meta_2x}


func run_headless_gates(assert_fn: Callable, root_node: Node = null) -> void:
	_assert_fn = assert_fn
	_root_node = root_node
	_test_g24_headless()
	_cleanup_temp_dir()
	_root_node = null
	_assert_fn = Callable()


func _test_g24_headless() -> void:
	var fix: Dictionary = _generate_fixture()
	var meta_1x: String = str(fix["meta_1x"])
	var meta_2x: String = str(fix["meta_2x"])
	var base_orphans: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))

	# 1. SpriteStack2D Path A+ shader uniforms, kinetics, build animation & socket decals
	var u := _SpriteStack2D.new()
	u.auto_animate = false
	u.render_mode = _SpriteStack2D.RenderMode.SINGLE_QUAD_FAST
	u.pixel_scale = 2.0
	u.position = Vector2(200.0, 200.0)
	_root_node.add_child(u)
	var err: Error = u.load_manifest(meta_1x)
	_assert_true(err == OK and not u._parts.is_empty(), "G24-PATH-A-PLUS load_manifest failed (err=%d)" % err)

	# Shader features on SingleQuadFast
	u.ghost_opacity = 0.65
	u.pusher_cutout_enabled = true
	u.pusher_body_half_xy = Vector2(12.0, 18.0)
	u.pusher_body_up = 14.0
	u.set_pusher_world_pos(Vector2(216.0, 208.0))
	u.emissive_blink_period = 0.6
	u.emissive_blink_duty = 0.45
	var pal_tex: ImageTexture = _make_dummy_palette_rows_tex()
	u.set_palette_rows_texture(pal_tex, 2, 4)
	u.palette_row_enabled = true
	u.palette_row_index = 1
	u._render_stack()

	var p0: Dictionary = u._parts[0]
	var f_mat: ShaderMaterial = p0.get("fast_material", null)
	var fs_mat: ShaderMaterial = p0.get("fast_shadow_material", null)
	_assert_true(f_mat != null and fs_mat != null and f_mat != fs_mat, "G24-PATH-A-PLUS fast/shadow materials must stay independent")
	_assert_true(is_equal_approx(float(f_mat.get_shader_parameter("ghost_opacity")), 0.65), "G24-PATH-A-PLUS ghost_opacity uniform mismatch")
	_assert_true(bool(f_mat.get_shader_parameter("pusher_cutout_enabled")), "G24-PATH-A-PLUS pusher_cutout_enabled uniform not set")
	var ploc: Vector2 = f_mat.get_shader_parameter("pusher_local_xy")
	_assert_true(is_equal_approx(ploc.x, 8.0) and is_equal_approx(ploc.y, 4.0), "G24-PATH-A-PLUS set_pusher_world_pos conversion mismatch: %s" % str(ploc))
	_assert_true(bool(f_mat.get_shader_parameter("palette_row_enabled")) and int(f_mat.get_shader_parameter("palette_row_index")) == 1, "G24-PATH-A-PLUS palette_row uniforms not set")
	_assert_true(u.is_processing(), "G24-PATH-A-PLUS emissive_blink_period > 0 must wake _process()")
	u._process(0.15)
	_assert_true(float(f_mat.get_shader_parameter("emissive_blink_time")) > 0.0, "G24-PATH-A-PLUS emissive_blink_time did not advance")
	u.emissive_blink_period = 0.0
	_assert_true(not u.is_processing(), "G24-PATH-A-PLUS clearing emissive_blink_period must return node to CPU sleep")

	# 2. Velocity tilt -> shear & squash-stretch
	u.apply_velocity_tilt(Vector2(120.0, 0.0), Vector2(0.0, 180.0))
	_assert_true(u.slice_shear_xy.length() > 1.0, "G24-PATH-A-PLUS apply_velocity_tilt failed to apply slice_shear_xy")
	_assert_true(absf(u.squash_stretch - 1.0) > 0.02, "G24-PATH-A-PLUS apply_velocity_tilt failed to modulate squash_stretch")
	u.apply_velocity_tilt(Vector2.ZERO, Vector2.ZERO)
	_assert_true(u.slice_shear_xy.is_equal_approx(Vector2.ZERO) and is_equal_approx(u.squash_stretch, 1.0), "G24-PATH-A-PLUS zero velocity tilt must restore neutral rest pose")

	# 3. Slice-by-slice construction animation -> wakes, animates, completes & sleeps
	u.trigger_slice_build(0.30, 32.0, 0.5)
	_assert_true(u.is_processing(), "G24-PATH-A-PLUS trigger_slice_build must wake _process()")
	u._process(0.12)
	_assert_true(u.is_processing(), "G24-PATH-A-PLUS slice build should still be active at t=0.12/0.30")
	u._process(0.25)
	_assert_true(not u.is_processing(), "G24-PATH-A-PLUS slice build must auto-sleep on completion")

	# 4. Billboard-at-Socket (attach_socket_decal)
	_assert_true(not u._sockets.is_empty(), "G24-PATH-A-PLUS grizzly_v2 expected >= 1 socket")
	var sid: String = str(u._sockets[0]["id"])
	var decal := Sprite2D.new()
	u.add_child(decal)
	var attached: bool = u.attach_socket_decal(sid, decal, Vector2(0.0, -4.0), true, true)
	_assert_true(attached, "G24-PATH-A-PLUS attach_socket_decal returned false for '%s'" % sid)
	u.yaw_deg = 0.0
	u._render_stack()
	var pos_0: Vector2 = decal.position
	u.yaw_deg = 120.0
	u._render_stack()
	var pos_120: Vector2 = decal.position
	_assert_true(pos_0.distance_to(pos_120) > 2.0, "G24-PATH-A-PLUS socket decal did not track yaw rotation (pos0=%s pos120=%s)" % [str(pos_0), str(pos_120)])
	u.detach_socket_decal(sid)

	# 5. SpriteStackAngleCache2D lazy quantized angle cache + LRU eviction + 2x Scale2x manifest load
	var cache := _SpriteStackAngleCache2D.new()
	cache.steps = 48
	cache.max_cached_angles = 4
	cache.outline_mode = 1
	cache.include_shadow = true
	_root_node.add_child(cache)
	var cerr: Error = cache.load_manifest(meta_1x)
	_assert_true(cerr == OK, "G24-PATH-A-PLUS SpriteStackAngleCache2D.load_manifest(1x) failed (err=%d)" % cerr)

	var e_miss: Dictionary = cache.get_angle_entry(0.0)
	_assert_true(not e_miss.is_empty() and not bool(e_miss["cache_hit"]), "G24-PATH-A-PLUS first angle lookup must be cache miss")
	var e_hit: Dictionary = cache.get_angle_entry(1.0)  # 1 deg snaps to bin 0 at steps=48 (7.5 deg/step)
	_assert_true(bool(e_hit.get("cache_hit", false)) and int(e_hit["angle_idx"]) == int(e_miss["angle_idx"]), "G24-PATH-A-PLUS quantized angle cache hit failed")

	var test_spr := Sprite2D.new()
	_root_node.add_child(test_spr)
	var bound: Dictionary = cache.apply_to_sprite(test_spr, 45.0, 2.0)
	_assert_true(not bound.is_empty() and test_spr.texture != null and test_spr.scale.is_equal_approx(Vector2(2.0, 2.0)), "G24-PATH-A-PLUS apply_to_sprite failed to bind texture/scale")

	# Trigger LRU eviction (max_cached_angles = 4, prewarm 6 distinct angles)
	cache.prewarm_angles(6)
	var st: Dictionary = cache.get_stats()
	_assert_true(int(st["cached_angles"]) <= 4 and int(st["evictions"]) >= 2, "G24-PATH-A-PLUS LRU eviction failed: stats=%s" % str(st))

	# Verify Scale2x 2x manifest also loads cleanly into SpriteStack2D
	var err2: Error = u.load_manifest(meta_2x)
	_assert_true(err2 == OK and not u._parts.is_empty(), "G24-PATH-A-PLUS Scale2x 2x manifest failed to load in SpriteStack2D")

	# Clean synchronous teardown -> orphans_delta == 0
	_root_node.remove_child(test_spr)
	test_spr.free()
	_root_node.remove_child(cache)
	cache.free()
	_root_node.remove_child(u)
	u.free()
	var orphans_d: int = maxi(0, int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)) - base_orphans)
	_assert_true(orphans_d == 0, "G24-PATH-A-PLUS headless orphan leak: delta=%d" % orphans_d)

	print("PASS G24-PATH-A-PLUS: shader_fx | velocity_tilt | slice_build_sleep | socket_decal | AngleCache(hits=%d,evict=%d) | scale2x_2x | orphans=%d" % [int(st["hits"]), int(st["evictions"]), orphans_d])


# ---------------------------------------------------------------------------
# Live Vulkan Gate: G24-PATH-A-PLUS-VK
# ---------------------------------------------------------------------------

func start_vulkan_gate(root_node: Node) -> void:
	_root_node = root_node
	_root_vp = root_node as Viewport
	_vk_tick = 0
	_vk_baseline_orphans = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	var fix: Dictionary = _generate_fixture()
	var meta_1x: String = str(fix["meta_1x"])

	_vk_holder = Control.new()
	_vk_holder.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_root_node.add_child(_vk_holder)

	_vk_stack = _SpriteStack2D.new()
	_vk_stack.auto_animate = false
	_vk_stack.render_mode = _SpriteStack2D.RenderMode.SINGLE_QUAD_FAST
	_vk_stack.pixel_scale = 3.0
	_vk_stack.position = Vector2(360.0, 320.0)
	_vk_holder.add_child(_vk_stack)
	_vk_stack.load_manifest(meta_1x)
	_vk_stack.ghost_opacity = 0.72
	_vk_stack.pusher_cutout_enabled = true
	_vk_stack.set_pusher_world_pos(Vector2(364.0, 320.0))
	_vk_stack.emissive_blink_period = 0.8
	_vk_stack.set_palette_rows_texture(_make_dummy_palette_rows_tex(), 2, 4)
	_vk_stack.palette_row_enabled = true
	_vk_stack.palette_row_index = 1
	_vk_stack.apply_velocity_tilt(Vector2(90.0, 0.0), Vector2(0.0, 120.0))

	if not _vk_stack._sockets.is_empty():
		var dec_spr := Sprite2D.new()
		var dimg := Image.create(4, 4, false, Image.FORMAT_RGBA8)
		dimg.fill(Color(0.22, 0.92, 1.0, 1.0))
		dec_spr.texture = ImageTexture.create_from_image(dimg)
		_vk_stack.add_child(dec_spr)
		_vk_stack.attach_socket_decal(str(_vk_stack._sockets[0]["id"]), dec_spr, Vector2.ZERO, false, true)

	_vk_cache = _SpriteStackAngleCache2D.new()
	_vk_cache.steps = 48
	_vk_holder.add_child(_vk_cache)
	_vk_cache.load_manifest(meta_1x)
	_vk_sprite = Sprite2D.new()
	_vk_sprite.position = Vector2(680.0, 320.0)
	_vk_holder.add_child(_vk_sprite)
	_vk_cache.apply_to_sprite(_vk_sprite, 45.0, 3.0)


func _dispose_vk_sync() -> void:
	if _vk_holder != null and is_instance_valid(_vk_holder):
		if _vk_holder.get_parent() != null:
			_vk_holder.get_parent().remove_child(_vk_holder)
		_vk_holder.free()
	_vk_holder = null
	_vk_stack = null
	_vk_cache = null
	_vk_sprite = null


func step_vulkan_gate(assert_fn: Callable) -> bool:
	_assert_fn = assert_fn
	_vk_tick += 1
	if _vk_holder == null or not is_instance_valid(_vk_holder):
		return true
	if _vk_tick == 4:
		var img: Image = _root_vp.get_texture().get_image()
		_assert_true(img != null and not img.is_empty(), "G24-PATH-A-PLUS-VK viewport capture empty")
		var fm0: ShaderMaterial = _vk_stack._parts[0].get("fast_material", null)
		_assert_true(fm0 != null and float(fm0.get_shader_parameter("emissive_blink_time")) > 0.0, "G24-PATH-A-PLUS-VK emissive_blink_time did not advance in live tree")
		var st: Dictionary = _vk_cache.get_stats()
		_assert_true(int(st["cached_angles"]) == 1 and _vk_sprite.texture != null, "G24-PATH-A-PLUS-VK angle cache sprite texture invalid")
		_dispose_vk_sync()
		var orphans_d: int = maxi(0, int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)) - _vk_baseline_orphans)
		_assert_true(orphans_d == 0, "G24-PATH-A-PLUS-VK orphan leak: delta=%d" % orphans_d)
		_cleanup_temp_dir()
		print("PASS G24-PATH-A-PLUS-VK: SingleQuadFast+FX+Decal+AngleCache rendered & disposed | orphans=%d" % orphans_d)
		return true
	return false


func cleanup() -> void:
	_dispose_vk_sync()
	_cleanup_temp_dir()
	_root_node = null
	_root_vp = null
	_assert_fn = Callable()
