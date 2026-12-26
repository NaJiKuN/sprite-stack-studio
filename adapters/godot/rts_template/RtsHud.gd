@tool
extends Control

## VoxelStack Studio v1.5.2 — Lean Texel-Snapped RTS HUD & Clickable Minimap (`RtsHud.gd`)

signal minimap_clicked_vs(world_xy: Vector2)
signal build_mode_toggled(active: bool)

var rig: Control = null
var terrain: MeshInstance3D = null
var box_select_rect: Rect2 = Rect2()
var show_box_select: bool = false
var _hud_units: Array[Dictionary] = []
var _minimap_rect: TextureRect = null
var _status_label: Label = null
var _build_btn: Button = null
var _minimap_sz: int = 136


func setup_hud(p_rig: Control, p_terrain: MeshInstance3D) -> void:
	rig = p_rig
	terrain = p_terrain
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE

	_status_label = Label.new()
	_status_label.position = Vector2(14.0, 12.0)
	_status_label.text = "VoxelStack RTS (v1.5.2) | LMB: Pick/Box | RMB: Move | 1-5: Squads | B: Build | R: Restart"
	add_child(_status_label)

	_build_btn = Button.new()
	_build_btn.text = "Build Mode (B)"
	_build_btn.toggle_mode = true
	_build_btn.position = Vector2(14.0, 40.0)
	_build_btn.toggled.connect(func(on: bool) -> void: build_mode_toggled.emit(on))
	add_child(_build_btn)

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
	_minimap_rect.gui_input.connect(_on_minimap_input)
	add_child(_minimap_rect)
	refresh_minimap()


func refresh_minimap() -> void:
	if _minimap_rect == null or terrain == null or not terrain.has_method("generate_minimap_image"):
		return
	var img: Image = terrain.call("generate_minimap_image", 128)
	if img != null and not img.is_empty():
		_minimap_rect.texture = ImageTexture.create_from_image(img)


func update_hud_units(units_with_ents: Array[Dictionary], match_state: String = "playing") -> void:
	_hud_units = units_with_ents
	if _status_label != null:
		if match_state == "victory":
			_status_label.text = "VICTORY! Press R to Restart"
		elif match_state == "defeat":
			_status_label.text = "DEFEAT! Press R to Restart"
		else:
			_status_label.text = "VoxelStack RTS (v1.5.2) | LMB: Pick/Box | RMB: Move | 1-5: Squads | B: Build | R: Restart"
	queue_redraw()


func _on_minimap_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		var lp: Vector2 = event.position
		var hw: float = float(terrain.get("world_half_w")) if terrain != null else 512.0
		var hd: float = float(terrain.get("world_half_d")) if terrain != null else 512.0
		var u: float = clampf(lp.x / maxf(1.0, _minimap_rect.size.x), 0.0, 1.0)
		var v: float = clampf(lp.y / maxf(1.0, _minimap_rect.size.y), 0.0, 1.0)
		minimap_clicked_vs.emit(Vector2((u * 2.0 - 1.0) * hw, ((1.0 - v) * 2.0 - 1.0) * hd))


func _draw() -> void:
	if rig == null:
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
