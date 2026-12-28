@tool
extends RefCounted

## VoxelStack Studio v1.5.4 — Gate G23 Path A Turbo Performance & Integrity Verification
## G23-PATH-A-PERF (Headless + Live Vulkan).

const _SpriteStack2D := preload("res://SpriteStack2D.gd")
const _SpriteStackBatch2D := preload("res://SpriteStackBatch2D.gd")

const TEMP_DIR := "user://_test_g23_path_a"

var _assert_fn: Callable = Callable()
var _root_node: Node = null
var _root_vp: Viewport = null

var _vk_tick: int = 0
var _vk_holder: Control = null
var _vk_batch: Node2D = null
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


func _generate_path_a_fixture() -> String:
	_cleanup_temp_dir()
	var tmp_abs: String = ProjectSettings.globalize_path(TEMP_DIR)
	DirAccess.make_dir_recursive_absolute(tmp_abs)
	var cli_py: String = ProjectSettings.globalize_path("res://").path_join("../../cli.py").simplify_path()
	var out_dir: String = tmp_abs.path_join("grizzly_pa")
	var vsvox_p: String = ProjectSettings.globalize_path("res://vertical_slice/assets/grizzly_v2.vsvox")
	var out_log: Array = []
	var rc: int = OS.execute("python3", [cli_py, "export-path-a", vsvox_p, "--out", out_dir], out_log, true)
	var meta_p: String = out_dir.path_join("metadata.json")
	_assert_true(rc == 0 and FileAccess.file_exists(meta_p), "G23-PATH-A-PERF cli export-path-a failed (rc=%d)" % rc)
	return meta_p


func _populate_200_batch(batch: Node2D, meta_path: String) -> Array[Node2D]:
	var units: Array[Node2D] = []
	batch.outline_mode = 1
	batch.inner_outline_enabled = true
	batch.y_band_height = 0
	for i in range(200):
		var u := _SpriteStack2D.new()
		u.auto_animate = false
		u.use_shared_outline_batch = true
		u.render_mode = _SpriteStack2D.RenderMode.SINGLE_QUAD_FAST
		u.pixel_scale = 2.0
		u.position = Vector2(40.0 + float(i % 20) * 60.0, 40.0 + float(i / 20) * 64.0)
		# CRITICAL: batch.add_child(u) BEFORE u.load_manifest()!
		batch.add_child(u)
		var err: Error = u.load_manifest(meta_path)
		if i == 0:
			_assert_true(err == OK and not u._parts.is_empty(), "G23-PATH-A-PERF load_manifest failed (err=%d)" % err)
		units.append(u)
	return units


func run_headless_gates(assert_fn: Callable, root_node: Node = null) -> void:
	_assert_fn = assert_fn
	_root_node = root_node
	_test_g23_path_a_perf_headless()
	_cleanup_temp_dir()
	_root_node = null
	_assert_fn = Callable()


func _test_g23_path_a_perf_headless() -> void:
	var meta_path: String = _generate_path_a_fixture()
	var base_orphans: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))

	var batch := _SpriteStackBatch2D.new()
	_root_node.add_child(batch)
	var units: Array[Node2D] = _populate_200_batch(batch, meta_path)
	if not batch.is_inside_tree():
		batch._enter_tree()

	var u0: Node2D = units[0]
	var u_last: Node2D = units[199]

	# 1. add_child(u) BEFORE load_manifest() preserves _batch_encode_id_alpha & _batch_unit_id_5b
	_assert_true(bool(u0.get("_batch_encode_id_alpha")) and int(u0.get("_batch_unit_id_5b")) >= 1 and int(u0.get("_batch_unit_id_5b")) <= 30, "G23-PATH-A-PERF add_child-before-load lost batch id encoding on u0")
	_assert_true(bool(u_last.get("_batch_encode_id_alpha")) and int(u_last.get("_batch_unit_id_5b")) >= 1 and int(u_last.get("_batch_unit_id_5b")) <= 30, "G23-PATH-A-PERF add_child-before-load lost batch id encoding on u199")

	# 2. Dual independent materials: fast_material (shadow_only_pass==false) vs fast_shadow_material (shadow_only_pass==true)
	var p0: Dictionary = u0._parts[0]
	var f_mat: ShaderMaterial = p0.get("fast_material", null)
	var fs_mat: ShaderMaterial = p0.get("fast_shadow_material", null)
	_assert_true(f_mat != null and fs_mat != null and f_mat != fs_mat, "G23-PATH-A-PERF fast_material and fast_shadow_material must be separate instances")
	_assert_true(not bool(f_mat.get_shader_parameter("shadow_only_pass")), "G23-PATH-A-PERF fast_material shadow_only_pass must be false")
	_assert_true(bool(fs_mat.get_shader_parameter("shadow_only_pass")), "G23-PATH-A-PERF fast_shadow_material shadow_only_pass must be true")
	_assert_true(bool(f_mat.get_shader_parameter("encode_batch_id_alpha")), "G23-PATH-A-PERF fast_material encode_batch_id_alpha not applied after load_manifest")

	# 3. z_remap_lut physical slice indirection verified
	var atlas0: Dictionary = p0.get("atlas", {})
	var z_lut: PackedInt32Array = atlas0.get("z_remap_lut", PackedInt32Array())
	var spf: int = int(p0.get("slices_per_frame", 1))
	_assert_true(z_lut.size() >= spf and z_lut.size() > 0, "G23-PATH-A-PERF z_remap_lut missing or empty (lut=%d spf=%d)" % [z_lut.size(), spf])
	if z_lut.size() > 0:
		var syn_p: Dictionary = {"slice_w": 8, "slice_h": 8, "pivot_xy": Vector2(4.0, 4.0)}
		var syn_atlas: Dictionary = {
			"cols": 8, "origin_x": 0, "origin_y": 0, "stride_x": 8, "stride_y": 8,
			"z_remap_lut": PackedInt32Array([3, 1, 0, 2]),
			"tight_rects": [Vector4i(0, 0, 8, 8), Vector4i(0, 0, 8, 8), Vector4i(0, 0, 8, 8), Vector4i(0, 0, 8, 8)],
		}
		var rr: Array[Rect2] = _SpriteStack2D._resolve_slice_rects(syn_p, syn_atlas, 0)
		_assert_true(rr.size() >= 1 and is_equal_approx(rr[0].position.x, 24.0), "G23-PATH-A-PERF _resolve_slice_rects failed z_remap_lut indirection (got x=%.1f expected 24.0)" % (rr[0].position.x if not rr.is_empty() else -1.0))

	# 4. MultiMesh Swarm (y_band_height == 0 => 1 DC, shadow_mesh wider than main_mesh)
	var sw_err: Error = batch.register_swarm_asset("g23_swarm", meta_path, {"pixel_scale": 2.0, "cast_shadow": true})
	_assert_true(sw_err == OK, "G23-PATH-A-PERF register_swarm_asset failed (err=%d)" % sw_err)
	var insts: Array = []
	for i in range(200):
		insts.append({"pos": Vector2(float(i % 20) * 48.0, float(i / 20) * 48.0), "team_rgb": Color(0.2, 0.8, 1.0), "use_team": true})
	batch.set_swarm_instances("g23_swarm", insts)
	_assert_true(batch.get_swarm_draw_call_count("g23_swarm") == 1, "G23-PATH-A-PERF swarm expected 1 DC with y_band_height=0 (got %d)" % batch.get_swarm_draw_call_count("g23_swarm"))
	var sb_d: Dictionary = batch._swarm_batches["g23_swarm"]
	var main_aabb: AABB = (sb_d["main_mesh"] as ArrayMesh).get_aabb()
	var shd_aabb: AABB = (sb_d["shadow_mesh"] as ArrayMesh).get_aabb()
	_assert_true(shd_aabb.size.x > main_aabb.size.x, "G23-PATH-A-PERF swarm shadow_mesh width (%.2f) must exceed main_mesh width (%.2f)" % [shd_aabb.size.x, main_aabb.size.x])

	# 5. outline_mode = 0 with inner_outline_enabled = true keeps encode_batch_id_alpha == false
	batch.outline_mode = 0
	batch.inner_outline_enabled = true
	_assert_true(not bool(u0.get("_batch_encode_id_alpha")) and not bool(f_mat.get_shader_parameter("encode_batch_id_alpha")), "G23-PATH-A-PERF outline_mode=0 must disable encode_batch_id_alpha")
	_assert_true(not bool((sb_d["main_material"] as ShaderMaterial).get_shader_parameter("encode_batch_id_alpha")), "G23-PATH-A-PERF outline_mode=0 must disable swarm encode_batch_id_alpha")

	# 6. Idle CPU sleep
	_assert_true(not u0.is_processing(), "G23-PATH-A-PERF idle SpriteStack2D must sleep (not is_processing())")

	# 7. Synchronous cleanup -> orphans_delta == 0
	if not batch.is_inside_tree():
		batch._exit_tree()
	_root_node.remove_child(batch)
	batch.free()
	var orphans_d: int = maxi(0, int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)) - base_orphans)
	_assert_true(orphans_d == 0, "G23-PATH-A-PERF orphan leak after sync free: delta=%d" % orphans_d)

	print("PASS G23-PATH-A-PERF: 200uSingleQuad | add_child_before_load | dual_mats | z_remap_lut(%d) | Swarm(1DC,shd=%.1f>main=%.1f) | outline0_safe | sleep | orphans=%d" % [z_lut.size(), shd_aabb.size.x, main_aabb.size.x, orphans_d])


# ---------------------------------------------------------------------------
# Live Vulkan Gate: G23-PATH-A-PERF-VK
# ---------------------------------------------------------------------------

func start_vulkan_gate(root_node: Node) -> void:
	_root_node = root_node
	_root_vp = root_node as Viewport
	_vk_tick = 0
	_vk_baseline_orphans = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	var meta_path: String = _generate_path_a_fixture()
	_vk_holder = Control.new()
	_vk_holder.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_root_node.add_child(_vk_holder)
	_vk_batch = _SpriteStackBatch2D.new()
	_vk_holder.add_child(_vk_batch)
	_populate_200_batch(_vk_batch, meta_path)
	_vk_batch.register_swarm_asset("g23_vk_swarm", meta_path, {"pixel_scale": 2.0, "cast_shadow": true})
	var insts: Array = []
	for i in range(200):
		insts.append({"pos": Vector2(40.0 + float(i % 20) * 60.0, 40.0 + float(i / 20) * 32.0), "team_rgb": Color(0.95, 0.35, 0.25), "use_team": true})
	_vk_batch.set_swarm_instances("g23_vk_swarm", insts)


func _dispose_vk_sync() -> void:
	if _vk_holder != null and is_instance_valid(_vk_holder):
		if _vk_holder.get_parent() != null:
			_vk_holder.get_parent().remove_child(_vk_holder)
		_vk_holder.free()
	_vk_holder = null
	_vk_batch = null


func step_vulkan_gate(assert_fn: Callable) -> bool:
	_assert_fn = assert_fn
	_vk_tick += 1
	if _vk_batch == null or not is_instance_valid(_vk_batch):
		return true
	if _vk_tick == 4:
		_assert_true(_vk_batch._bound_units.size() == 200, "G23-PATH-A-PERF-VK expected 200 bound units (got %d)" % _vk_batch._bound_units.size())
		_assert_true(_vk_batch.get_swarm_draw_call_count("g23_vk_swarm") == 1, "G23-PATH-A-PERF-VK expected 1 swarm DC")
		var img: Image = _root_vp.get_texture().get_image()
		_assert_true(img != null and not img.is_empty(), "G23-PATH-A-PERF-VK viewport capture empty")
		_dispose_vk_sync()
		var orphans_d: int = maxi(0, int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)) - _vk_baseline_orphans)
		_assert_true(orphans_d == 0, "G23-PATH-A-PERF-VK orphan leak: delta=%d" % orphans_d)
		_cleanup_temp_dir()
		print("PASS G23-PATH-A-PERF-VK: 200u+Swarm(1DC) rendered & disposed | orphans=%d" % orphans_d)
		return true
	return false


func cleanup() -> void:
	_dispose_vk_sync()
	_cleanup_temp_dir()
	_root_node = null
	_root_vp = null
	_assert_fn = Callable()
