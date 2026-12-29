@tool
extends Control

## VoxelStack Studio v1.5.6 — Lean Texel-Snapped RTS HUD & Live Tactical Minimap (`RtsHud.gd`)

signal minimap_clicked_vs(world_xy: Vector2)
signal build_mode_toggled(active: bool)
signal queue_unit_requested(asset_id: String)
signal autopilot_toggled(enabled: bool)
signal tactical_order_requested(order_name: String)
signal building_code_selected(bcode: int)
signal ability_requested()
signal lobby_requested()

var rig: Control = null
var terrain: MeshInstance3D = null
var box_select_rect: Rect2 = Rect2()
var show_box_select: bool = false

var _hud_units: Array[Dictionary] = []
var _minimap_rect: TextureRect = null
var _minimap_overlay: Control = null
var _status_label: Label = null
var _economy_label: Label = null
var _queue_label: Label = null
var _build_btn: Button = null
var _autopilot_btn: Button = null
var _ability_btn: Button = null
var _lobby_btn: Button = null
var _queue_bar: HBoxContainer = null
var _minimap_sz: int = 136

# Cached live minimap state (updated cleanly from sim in `update_hud_state`)
var _mm_units: Array[Dictionary] = []
var _mm_nodes: Array[Dictionary] = []
var _mm_autopilot: bool = false
var _mm_credits: int = 0
var _mm_power_gen: int = 0
var _mm_power_drain: int = 0
var _mm_low_power: bool = false
var _mm_tier: int = 1
var _mm_radar_online: bool = true
var _mm_arch_id: String = ""
var _mm_queue_text: String = "Queue: idle"
var _mm_dragging: bool = false
var _mm_replay_mode: bool = false
var _mm_replay_tick: int = 0
var _mm_replay_target: int = 0
var _queue_buttons: Array[Dictionary] = []


class _MinimapOverlay:
	extends Control
	var hud: Control = null

	func _draw() -> void:
		if hud == null or not hud.has_method("_draw_minimap_overlay"):
			return
		hud.call("_draw_minimap_overlay", self)


func setup_hud(p_rig: Control, p_terrain: MeshInstance3D) -> void:
	rig = p_rig
	terrain = p_terrain
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE

	_status_label = Label.new()
	_status_label.position = Vector2(14.0, 10.0)
	_status_label.text = "VoxelStack RTS (v1.5.6) | LMB: Pick/Box | RMB: Move | A/P/S/H: Orders | Q: Ability | B: Build | L: Lobby | F5/F9: Save/Load | F8: Autopilot"
	add_child(_status_label)

	_economy_label = Label.new()
	_economy_label.position = Vector2(14.0, 32.0)
	_economy_label.text = "Credits: 0 | Autopilot: OFF"
	add_child(_economy_label)

	_build_btn = Button.new()
	_build_btn.text = "Build (B)"
	_build_btn.toggle_mode = true
	_build_btn.position = Vector2(14.0, 56.0)
	_build_btn.toggled.connect(func(on: bool) -> void: build_mode_toggled.emit(on))
	add_child(_build_btn)

	_autopilot_btn = Button.new()
	_autopilot_btn.text = "Autopilot (F8): OFF"
	_autopilot_btn.toggle_mode = true
	_autopilot_btn.position = Vector2(104.0, 56.0)
	_autopilot_btn.toggled.connect(func(on: bool) -> void:
		set_autopilot_enabled(on)
		autopilot_toggled.emit(on)
	)
	add_child(_autopilot_btn)

	_ability_btn = Button.new()
	_ability_btn.text = "Ability (Q)"
	_ability_btn.position = Vector2(262.0, 56.0)
	_ability_btn.pressed.connect(func() -> void: ability_requested.emit())
	add_child(_ability_btn)

	_lobby_btn = Button.new()
	_lobby_btn.text = "Lobby (L)"
	_lobby_btn.position = Vector2(356.0, 56.0)
	_lobby_btn.pressed.connect(func() -> void: lobby_requested.emit())
	add_child(_lobby_btn)

	# Compact bottom-left factory queue & tactical order strip
	var bottom_box := VBoxContainer.new()
	bottom_box.anchor_left = 0.0; bottom_box.anchor_right = 0.0
	bottom_box.anchor_top = 1.0; bottom_box.anchor_bottom = 1.0
	bottom_box.offset_left = 14.0
	bottom_box.offset_right = 420.0
	bottom_box.offset_top = -66.0
	bottom_box.offset_bottom = -12.0
	bottom_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(bottom_box)

	_queue_label = Label.new()
	_queue_label.text = _mm_queue_text
	bottom_box.add_child(_queue_label)

	_queue_bar = HBoxContainer.new()
	_queue_bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	for spec in [
		["+Trooper", "trooper"],
		["+Tank", "grizzly"],
		["+Mech", "mech_walker"],
		["+Skiff", "hover_skiff"],
		["+Gunship", "gunship"],
	]:
		var btn := Button.new()
		btn.text = spec[0]
		var aid: String = spec[1]
		btn.pressed.connect(func() -> void: queue_unit_requested.emit(aid))
		_queue_bar.add_child(btn)
	bottom_box.add_child(_queue_bar)

	_minimap_rect = TextureRect.new()
	_minimap_rect.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	_minimap_rect.custom_minimum_size = Vector2(_minimap_sz, _minimap_sz)
	_minimap_rect.size = Vector2(_minimap_sz, _minimap_sz)
	_minimap_rect.anchor_left = 1.0; _minimap_rect.anchor_right = 1.0
	_minimap_rect.anchor_top = 1.0; _minimap_rect.anchor_bottom = 1.0
	_minimap_rect.offset_left = -float(_minimap_sz + 14)
	_minimap_rect.offset_right = -14.0
	_minimap_rect.offset_top = -float(_minimap_sz + 14)
	_minimap_rect.offset_bottom = -14.0
	_minimap_rect.mouse_filter = Control.MOUSE_FILTER_STOP
	_minimap_rect.gui_input.connect(_on_minimap_input)
	add_child(_minimap_rect)

	_minimap_overlay = _MinimapOverlay.new()
	_minimap_overlay.hud = self
	_minimap_overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_minimap_overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_minimap_rect.add_child(_minimap_overlay)

	refresh_minimap()


func _format_economy_text() -> String:
	var p_state: String = "LOW POWER" if _mm_low_power else "OK"
	if _mm_arch_id.is_empty() or _mm_arch_id == "legacy_skirmish":
		return "Credits: %d | Power: +%d/-%d (%s) | Autopilot: %s" % [_mm_credits, _mm_power_gen, _mm_power_drain, p_state, "ON" if _mm_autopilot else "OFF"]
	return "Credits: %d | Power: +%d/-%d (%s) | Tier %d | Autopilot: %s" % [_mm_credits, _mm_power_gen, _mm_power_drain, p_state, _mm_tier, "ON" if _mm_autopilot else "OFF"]


func set_autopilot_enabled(on: bool) -> void:
	_mm_autopilot = on
	if _autopilot_btn != null:
		_autopilot_btn.set_pressed_no_signal(on)
		_autopilot_btn.text = "Autopilot (F8): %s" % ("ON" if on else "OFF")
	if _economy_label != null:
		_economy_label.text = _format_economy_text()


func set_build_mode(on: bool) -> void:
	if _build_btn != null:
		_build_btn.set_pressed_no_signal(on)


func refresh_minimap() -> void:
	if _minimap_rect == null or terrain == null or not is_instance_valid(terrain) or not terrain.has_method("generate_minimap_image"):
		return
	var img: Image = terrain.call("generate_minimap_image", 128)
	if img != null and not img.is_empty():
		_minimap_rect.texture = ImageTexture.create_from_image(img)
	if _minimap_overlay != null:
		_minimap_overlay.queue_redraw()


func rebind_rig(p_rig: Control, p_terrain: MeshInstance3D) -> void:
	rig = p_rig
	terrain = p_terrain
	_hud_units.clear()
	_mm_arch_id = ""
	_mm_replay_mode = false
	_mm_replay_tick = 0
	_mm_replay_target = 0
	if is_instance_valid(terrain):
		refresh_minimap()
	queue_redraw()
	if _minimap_overlay != null:
		_minimap_overlay.queue_redraw()


func _rebuild_queue_buttons_for_faction(sim: RefCounted, arch_id: String) -> void:
	if _queue_bar == null or sim == null or sim.get("faction_db") == null:
		return
	for child in _queue_bar.get_children():
		child.queue_free()
	_queue_buttons.clear()
	var u_defs: Array = sim.faction_db.get_faction_units(arch_id)
	for ud in u_defs:
		var sid: String = str(ud["spec_id"])
		var btn := Button.new()
		btn.text = "+%s" % str(ud.get("display_name", sid))
		btn.pressed.connect(func() -> void: queue_unit_requested.emit(sid))
		_queue_bar.add_child(btn)
		_queue_buttons.append({"btn": btn, "prereq_tags": ud.get("prereq_tags", [])})


func update_hud_state(sim: RefCounted, autopilot_on: bool = false, replay_target_tick: int = 0) -> void:
	if sim == null:
		return
	_mm_replay_mode = bool(sim.get("replay_mode"))
	_mm_replay_tick = int(sim.get("sim_tick"))
	_mm_replay_target = replay_target_tick
	var cred_raw = sim.get("credits_i64")
	if (cred_raw is PackedInt64Array or cred_raw is Array) and cred_raw.size() >= 1:
		_mm_credits = int(cred_raw[0])
	var pg_raw = sim.get("power_gen_i64")
	var pd_raw = sim.get("power_drain_i64")
	var lp_raw = sim.get("low_power_u8")
	var tr_raw = sim.get("tech_tier")
	if (pg_raw is PackedInt64Array or pg_raw is Array) and pg_raw.size() >= 1:
		_mm_power_gen = int(pg_raw[0])
	if (pd_raw is PackedInt64Array or pd_raw is Array) and pd_raw.size() >= 1:
		_mm_power_drain = int(pd_raw[0])
	if (lp_raw is PackedByteArray or lp_raw is Array) and lp_raw.size() >= 1:
		_mm_low_power = int(lp_raw[0]) != 0
	if (tr_raw is PackedInt32Array or tr_raw is Array) and tr_raw.size() >= 1:
		_mm_tier = int(tr_raw[0])
	_mm_radar_online = bool(sim.call("faction_has_radar", 0)) if sim.has_method("faction_has_radar") else true
	if sim.has_method("get_faction_archetype"):
		var cur_arch: String = str(sim.call("get_faction_archetype", 0))
		if cur_arch != _mm_arch_id:
			_mm_arch_id = cur_arch
			_rebuild_queue_buttons_for_faction(sim, cur_arch)
	for qb in _queue_buttons:
		var b: Button = qb["btn"]
		if b != null and is_instance_valid(b) and sim.has_method("has_faction_prereqs"):
			b.disabled = not bool(sim.call("has_faction_prereqs", 0, qb["prereq_tags"]))

	_mm_autopilot = autopilot_on
	if _economy_label != null:
		_economy_label.text = _format_economy_text()
	if _autopilot_btn != null:
		_autopilot_btn.set_pressed_no_signal(_mm_autopilot)
		_autopilot_btn.text = "Autopilot (F8): %s" % ("ON" if _mm_autopilot else "OFF")

	_mm_nodes.clear()
	var rn_raw = sim.get("resource_nodes")
	if rn_raw is Array:
		for rn in rn_raw:
			if rn is Dictionary and int(rn.get("remaining_i64", rn.get("amount_i64", 1))) > 0:
				_mm_nodes.append({
					"x": float(int(rn.get("x_q10", 0))) / 1024.0,
					"y": float(int(rn.get("y_q10", 0))) / 1024.0,
				})

	_mm_units.clear()
	var q_summary: String = "Queue: idle"
	var u_raw = sim.get("units")
	if u_raw is Array:
		for u in u_raw:
			if not (u is Dictionary) or not bool(u.get("alive", false)):
				continue
			var fac: int = int(u.get("faction", 0))
			var x_q10: int = int(u.get("x_q10", 0))
			var y_q10: int = int(u.get("y_q10", 0))
			if fac != 0 and sim.has_method("is_world_visible_q10") and not bool(sim.is_world_visible_q10(0, x_q10, y_q10)):
				continue
			_mm_units.append({
				"x": float(x_q10) / 1024.0,
				"y": float(y_q10) / 1024.0,
				"faction": fac,
				"building": bool(u.get("is_static_building", false)),
			})
			if fac == 0 and bool(u.get("is_static_building", false)) and str(u.get("role", "factory")) == "factory":
				var bq = u.get("build_queue")
				if bq is Array and not bq.is_empty():
					var prog: int = int(u.get("build_progress_ticks", 0)) >> 1
					q_summary = "Factory Queue (%d/5): %s [%dt]" % [bq.size(), ", ".join(PackedStringArray(bq)), prog]
	_mm_queue_text = q_summary
	if _queue_label != null:
		_queue_label.text = _mm_queue_text
	if _minimap_overlay != null:
		_minimap_overlay.queue_redraw()


func _format_status_text(match_state: String) -> String:
	var base: String = ""
	if match_state == "victory":
		base = "VICTORY! Press R to Restart"
	elif match_state == "defeat":
		base = "DEFEAT! Press R to Restart"
	else:
		base = "VoxelStack RTS (v1.5.6) | LMB: Pick/Box | RMB: Move | A/P/S/H: Orders | Q: Ability | B: Build | L: Lobby | F5/F9: Save/Load | F8: Autopilot"
	if _mm_replay_mode:
		if _mm_replay_target > 0 and _mm_replay_tick >= _mm_replay_target:
			return "[REPLAY COMPLETE T=%d/%d — ESC/L] %s" % [_mm_replay_tick, _mm_replay_target, base]
		return "[REPLAY T=%d/%d] %s" % [_mm_replay_tick, _mm_replay_target, base]
	return base


func update_hud_units(units_with_ents: Array[Dictionary], match_state: String = "playing") -> void:
	_hud_units = units_with_ents
	if _status_label != null:
		_status_label.text = _format_status_text(match_state)
	queue_redraw()
	if _minimap_overlay != null:
		_minimap_overlay.queue_redraw()


func _emit_minimap_pos(lp: Vector2) -> void:
	if _minimap_rect == null:
		return
	var hw: float = float(terrain.get("world_half_w")) if (terrain != null and is_instance_valid(terrain)) else 512.0
	var hd: float = float(terrain.get("world_half_d")) if (terrain != null and is_instance_valid(terrain)) else 512.0
	var u: float = clampf(lp.x / maxf(1.0, _minimap_rect.size.x), 0.0, 1.0)
	var v: float = clampf(lp.y / maxf(1.0, _minimap_rect.size.y), 0.0, 1.0)
	minimap_clicked_vs.emit(Vector2((u * 2.0 - 1.0) * hw, ((1.0 - v) * 2.0 - 1.0) * hd))


func _on_minimap_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		_mm_dragging = event.pressed
		if event.pressed:
			_emit_minimap_pos(event.position)
		_minimap_rect.accept_event()
	elif event is InputEventMouseMotion and _mm_dragging:
		if (event.button_mask & MOUSE_BUTTON_MASK_LEFT) == 0:
			_mm_dragging = false
			return
		_emit_minimap_pos(event.position)
		_minimap_rect.accept_event()


func _world_to_minimap(wx: float, wy: float, sz: Vector2) -> Vector2:
	var hw: float = float(terrain.get("world_half_w")) if (terrain != null and is_instance_valid(terrain)) else 512.0
	var hd: float = float(terrain.get("world_half_d")) if (terrain != null and is_instance_valid(terrain)) else 512.0
	var u: float = clampf((wx / maxf(1.0, hw)) * 0.5 + 0.5, 0.0, 1.0)
	var v: float = clampf(1.0 - ((wy / maxf(1.0, hd)) * 0.5 + 0.5), 0.0, 1.0)
	return Vector2(u * sz.x, v * sz.y)


func _draw_minimap_overlay(ov: Control) -> void:
	var sz: Vector2 = ov.size
	if sz.x <= 1.0:
		return
	for rn in _mm_nodes:
		var p: Vector2 = _world_to_minimap(float(rn["x"]), float(rn["y"]), sz)
		ov.draw_rect(Rect2(p - Vector2(2.0, 2.0), Vector2(4.0, 4.0)), Color(1.0, 0.84, 0.20, 0.95), true)
	for mu in _mm_units:
		var mf: int = int(mu["faction"])
		if mf != 0 and not _mm_radar_online:
			continue
		var p: Vector2 = _world_to_minimap(float(mu["x"]), float(mu["y"]), sz)
		var col: Color = Color(0.26, 0.72, 1.0, 0.98) if mf == 0 else (Color(0.98, 0.30, 0.24, 0.98) if mf == 1 else Color(0.94, 0.76, 0.18, 0.98))
		var half_s: float = 2.5 if bool(mu["building"]) else 1.5
		ov.draw_rect(Rect2(p - Vector2(half_s, half_s), Vector2(half_s * 2.0, half_s * 2.0)), col, true)

	if not _mm_radar_online:
		ov.draw_rect(Rect2(Vector2.ZERO, sz), Color(0.06, 0.04, 0.04, 0.42), true)
		ov.draw_rect(Rect2(Vector2(4.0, sz.y * 0.5 - 10.0), Vector2(sz.x - 8.0, 20.0)), Color(0.55, 0.10, 0.08, 0.85), true)

	if rig != null and is_instance_valid(rig) and rig.has_method("get_world_view_size"):
		var cc_raw = rig.get("cam_center_vs")
		var cc: Vector3 = cc_raw if cc_raw is Vector3 else Vector3.ZERO
		var wv: Vector2 = rig.call("get_world_view_size")
		var elev_deg: float = float(rig.get("cam_elev_deg")) if rig.get("cam_elev_deg") != null else 42.8
		var sin_e: float = maxf(0.25, sin(deg_to_rad(elev_deg)))
		var half_w: float = wv.x * 0.5
		var half_h: float = (wv.y * 0.5) / sin_e
		var p_tl: Vector2 = _world_to_minimap(cc.x - half_w, cc.y + half_h, sz)
		var p_br: Vector2 = _world_to_minimap(cc.x + half_w, cc.y - half_h, sz)
		ov.draw_rect(Rect2(p_tl, (p_br - p_tl).abs()), Color(1.0, 1.0, 1.0, 0.85), false, 1.0)


func _draw() -> void:
	if rig == null or not is_instance_valid(rig):
		return
	for item in _hud_units:
		var ent: Dictionary = item["ent"]
		var hp_frac: float = clampf(float(item["hp_frac"]), 0.0, 1.0)
		var r: Rect2 = rig.call("get_entity_hud_rect_px", ent, true)
		var bar_w: float = clampf(r.size.x * 0.72, 20.0, 56.0)
		var bar_x: float = round(r.position.x + 0.5 * (r.size.x - bar_w))
		var bar_y: float = round(r.position.y - 8.0)
		draw_rect(Rect2(bar_x - 1.0, bar_y - 1.0, bar_w + 2.0, 6.0), Color(0.04, 0.05, 0.08, 0.85))
		var hp_col: Color = Color(0.20, 0.92, 0.42) if hp_frac > 0.5 else (Color(0.95, 0.74, 0.16) if hp_frac > 0.25 else Color(0.96, 0.24, 0.20))
		draw_rect(Rect2(bar_x, bar_y, round(bar_w * hp_frac), 4.0), hp_col)

	if show_box_select and box_select_rect.size.length() > 4.0:
		var br: Rect2 = box_select_rect.abs()
		draw_rect(br, Color(0.20, 0.94, 0.44, 0.16), true)
		draw_rect(br, Color(0.20, 0.94, 0.44, 0.92), false, 1.5)
