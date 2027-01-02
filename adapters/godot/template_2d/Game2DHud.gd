extends CanvasLayer

## 2D Voxel-Like Starter Template — Tactical HUD (v1.7.1).
## Uses built-in Godot types only (no SDK `class_name` annotations).

signal fow_toggled(enabled: bool)
signal xray_toggled(enabled: bool)
signal water_toggled(enabled: bool)
signal foliage_toggled(enabled: bool)
signal rotor_toggled(enabled: bool)
signal beacon_toggled(enabled: bool)
signal crater_tool_toggled(enabled: bool)
signal map_selected(map_name: String)
signal fire_requested()
signal vfx_preset_pressed()
signal quicksave_requested()
signal quickload_requested()
signal presenter_mode_selected(mode_name: String)
signal searchlight_toggled(enabled: bool)
signal vpl_steps_selected(steps: int)
signal sonic_wave_requested()
signal laser_beam_requested()
signal burrow_toggled(enabled: bool)
signal jumpjet_requested()
signal minimap_pan_requested(world_xy: Vector2)

const PRESENTER_LABELS: PackedStringArray = [
	"Nearest",
	"Sharp-Bilinear",
	"Integer",
	"CRT Subtle",
]
const PRESENTER_MODE_NAMES: PackedStringArray = [
	"nearest",
	"sharp_bilinear",
	"integer",
	"crt_subtle",
]
const VPL_STEP_OPTIONS: Array[int] = [0, 4, 8, 16]
const MINIMAP_SIZE_PX: float = 168.0

const COLOR_BG := Color(0.055, 0.075, 0.105, 0.88)
const COLOR_BG_GROUP := Color(0.075, 0.102, 0.142, 0.90)
const COLOR_BORDER := Color(0.27, 0.41, 0.56, 0.90)
const COLOR_BORDER_SUBTLE := Color(0.20, 0.30, 0.42, 0.82)
const COLOR_TEXT := Color(0.92, 0.96, 1.0, 1.0)
const COLOR_TEXT_MUTED := Color(0.64, 0.75, 0.86, 0.95)
const COLOR_ACCENT := Color(0.96, 0.78, 0.34, 1.0)
const COLOR_CYAN := Color(0.38, 0.86, 0.98, 1.0)


class _MinimapCanvas extends Control:
	signal pan_requested(world_xy: Vector2)

	var _tex: ImageTexture = null
	var _bounds_half: Vector2 = Vector2(512.0, 512.0)
	var _snapshot: Dictionary = {}
	var _dragging: bool = false

	func _init() -> void:
		custom_minimum_size = Vector2(MINIMAP_SIZE_PX, MINIMAP_SIZE_PX)
		mouse_filter = Control.MOUSE_FILTER_STOP
		clip_contents = true

	func _exit_tree() -> void:
		_tex = null
		_snapshot.clear()

	func set_terrain_texture(tex: ImageTexture, bounds_half: Vector2) -> void:
		_tex = tex
		_bounds_half = Vector2(
			maxf(16.0, absf(bounds_half.x) if is_finite(bounds_half.x) else 512.0),
			maxf(16.0, absf(bounds_half.y) if is_finite(bounds_half.y) else 512.0)
		)
		queue_redraw()

	func clear_texture() -> void:
		_tex = null
		_snapshot.clear()
		queue_redraw()

	func set_snapshot(snapshot: Dictionary) -> void:
		_snapshot = snapshot
		var bh_v: Variant = snapshot.get("bounds_half", null)
		if bh_v is Vector2:
			var bh: Vector2 = bh_v as Vector2
			if is_finite(bh.x) and is_finite(bh.y) and absf(bh.x) > 1.0 and absf(bh.y) > 1.0:
				_bounds_half = Vector2(absf(bh.x), absf(bh.y))
		queue_redraw()

	func _world_to_px(world_xy: Vector2, sz: Vector2) -> Vector2:
		var u: float = clampf((world_xy.x + _bounds_half.x) / (2.0 * _bounds_half.x), 0.0, 1.0)
		var v: float = clampf((world_xy.y + _bounds_half.y) / (2.0 * _bounds_half.y), 0.0, 1.0)
		return Vector2(u * sz.x, v * sz.y)

	func _px_to_world(local_pos: Vector2, sz: Vector2) -> Vector2:
		var u: float = clampf(local_pos.x / maxf(1.0, sz.x), 0.0, 1.0)
		var v: float = clampf(local_pos.y / maxf(1.0, sz.y), 0.0, 1.0)
		return Vector2((u * 2.0 - 1.0) * _bounds_half.x, (v * 2.0 - 1.0) * _bounds_half.y)

	func _gui_input(event: InputEvent) -> void:
		if event is InputEventMouseButton:
			var mb: InputEventMouseButton = event as InputEventMouseButton
			if mb.button_index == MOUSE_BUTTON_LEFT:
				if mb.pressed:
					_dragging = true
					pan_requested.emit(_px_to_world(mb.position, size))
				else:
					_dragging = false
				accept_event()
		elif event is InputEventMouseMotion and _dragging:
			var mm: InputEventMouseMotion = event as InputEventMouseMotion
			pan_requested.emit(_px_to_world(mm.position, size))
			accept_event()

	static func _role_color(kind: String) -> Color:
		match kind:
			"tank":
				return Color(0.28, 0.90, 0.62, 1.0)
			"trooper":
				return Color(0.42, 0.78, 1.0, 1.0)
			"rotor":
				return Color(0.22, 0.90, 1.0, 1.0)
			"jet":
				return Color(1.0, 0.58, 0.20, 1.0)
			"patrol":
				return Color(0.14, 0.88, 0.84, 1.0)
			_:
				return Color(0.84, 0.90, 0.96, 1.0)

	func _draw() -> void:
		var sz: Vector2 = size
		if sz.x <= 1.0 or sz.y <= 1.0:
			return
		draw_rect(Rect2(Vector2.ZERO, sz), Color(0.03, 0.05, 0.08, 1.0), true)
		if _tex != null:
			draw_texture_rect(_tex, Rect2(Vector2.ZERO, sz), false)

		# Subtle tactical crosshair grid
		var grid_col := Color(0.80, 0.90, 1.0, 0.07)
		draw_line(Vector2(sz.x * 0.5, 0.0), Vector2(sz.x * 0.5, sz.y), grid_col, 1.0)
		draw_line(Vector2(0.0, sz.y * 0.5), Vector2(sz.x, sz.y * 0.5), grid_col, 1.0)

		# Searchlight cone wedges
		var sl_v: Variant = _snapshot.get("searchlights", null)
		if sl_v is Array:
			for sv in (sl_v as Array):
				if not (sv is Dictionary):
					continue
				var sd: Dictionary = sv as Dictionary
				var orig_xy: Vector2 = sd.get("origin_xy", Vector2.ZERO) as Vector2
				var tgt_xy: Vector2 = sd.get("target_xy", orig_xy) as Vector2
				var cone_rad: float = clampf(float(sd.get("cone_rad", 0.32)), 0.02, 1.35)
				var range_vox: float = maxf(4.0, float(sd.get("range_vox", 160.0)))
				var col_v: Variant = sd.get("color", Color(1.0, 0.94, 0.72, 1.0))
				var base_col: Color = col_v as Color if col_v is Color else Color(1.0, 0.94, 0.72, 1.0)
				var dir_xy: Vector2 = tgt_xy - orig_xy
				if dir_xy.length_squared() <= 1e-4:
					continue
				var base_ang: float = dir_xy.angle()
				var pts := PackedVector2Array()
				pts.append(_world_to_px(orig_xy, sz))
				const SEGMENTS: int = 8
				for i in range(SEGMENTS + 1):
					var t: float = float(i) / float(SEGMENTS)
					var a: float = base_ang + lerpf(-cone_rad, cone_rad, t)
					var wp: Vector2 = orig_xy + Vector2(cos(a), sin(a)) * range_vox
					pts.append(_world_to_px(wp, sz))
				draw_colored_polygon(pts, Color(base_col.r, base_col.g, base_col.b, 0.24))
				var outline := pts.duplicate()
				outline.append(pts[0])
				draw_polyline(outline, Color(base_col.r, base_col.g, base_col.b, 0.58), 1.0)

		# Live unit markers
		var units_v: Variant = _snapshot.get("units", null)
		if units_v is Array:
			for uv in (units_v as Array):
				if not (uv is Dictionary):
					continue
				var ud: Dictionary = uv as Dictionary
				var uxy: Vector2 = ud.get("world_xy", Vector2.ZERO) as Vector2
				var kind_s: String = str(ud.get("kind", ""))
				var selected: bool = bool(ud.get("selected", false))
				var burrow_s: String = str(ud.get("burrow_state", "SURFACE"))
				var px: Vector2 = _world_to_px(uxy, sz)
				var col: Color = _role_color(kind_s)
				if burrow_s == "UNDERGROUND":
					col.a = 0.45
				var r: float = 3.5 if (kind_s == "tank" or kind_s == "patrol" or kind_s == "rotor" or kind_s == "jet") else 2.5
				if selected:
					draw_arc(px, r + 2.5, 0.0, TAU, 16, Color(1.0, 0.78, 0.22, 0.98), 1.5)
				draw_circle(px, r, col)

		# Camera viewport rectangle
		var cam_rect_v: Variant = _snapshot.get("camera_rect_world", null)
		if cam_rect_v is Rect2:
			var cr: Rect2 = cam_rect_v as Rect2
			if cr.size.x > 1.0 and cr.size.y > 1.0:
				var p0: Vector2 = _world_to_px(cr.position, sz)
				var p1: Vector2 = _world_to_px(cr.position + cr.size, sz)
				var min_p := Vector2(clampf(minf(p0.x, p1.x), 1.0, sz.x - 1.0), clampf(minf(p0.y, p1.y), 1.0, sz.y - 1.0))
				var max_p := Vector2(clampf(maxf(p0.x, p1.x), 1.0, sz.x - 1.0), clampf(maxf(p0.y, p1.y), 1.0, sz.y - 1.0))
				draw_rect(Rect2(min_p, max_p - min_p), Color(0.90, 0.96, 1.0, 0.92), false, 1.5)

		draw_rect(Rect2(Vector2.ZERO, sz), Color(0.32, 0.46, 0.62, 0.85), false, 1.0)


var _root: Control = null
var _panel: PanelContainer = null
var _cam_label: Label = null
var _hint_label: Label = null
var _status_label: Label = null
var _groups_flow: HFlowContainer = null
var _groups: Dictionary = {}
var _group_collapsed_pref: Dictionary = {}

var _fow_btn: Button = null
var _xray_btn: Button = null
var _water_btn: Button = null
var _foliage_btn: Button = null
var _rotor_btn: Button = null
var _beacon_btn: Button = null
var _crater_btn: Button = null
var _searchlight_btn: Button = null
var _burrow_btn: Button = null
var _vfx_btn: Button = null
var _map_opt: OptionButton = null
var _presenter_opt: OptionButton = null
var _vpl_opt: OptionButton = null
var _map_names: PackedStringArray = PackedStringArray()

# Selected unit status card
var _unit_card: PanelContainer = null
var _unit_title_lbl: Label = null
var _unit_pos_lbl: Label = null
var _unit_alt_lbl: Label = null
var _unit_burrow_lbl: Label = null
var _unit_override_lbl: Label = null
var _pending_unit_info: Dictionary = {}

# Interactive minimap
var _minimap_panel: PanelContainer = null
var _minimap_canvas: _MinimapCanvas = null
var _minimap_tex: ImageTexture = null
var _minimap_bounds_half: Vector2 = Vector2(512.0, 512.0)


func _ready() -> void:
	layer = 10
	_build_ui()


func _exit_tree() -> void:
	clear_minimap_texture()
	_groups.clear()


func clear_minimap_texture() -> void:
	if _minimap_canvas != null and is_instance_valid(_minimap_canvas):
		_minimap_canvas.clear_texture()
	_minimap_tex = null


func setup_maps(map_names: PackedStringArray, active_map: String) -> void:
	_map_names = map_names.duplicate()
	if _map_opt == null:
		return
	_map_opt.clear()
	var active_idx: int = 0
	for i in range(_map_names.size()):
		_map_opt.add_item(_map_names[i], i)
		if _map_names[i] == active_map:
			active_idx = i
	if _map_opt.item_count > 0:
		_map_opt.select(active_idx)


func _make_style(bg: Color, border: Color, pad_x: float = 8.0, pad_y: float = 5.0, radius: int = 4) -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.bg_color = bg
	s.border_color = border
	s.set_border_width_all(1)
	s.set_corner_radius_all(radius)
	s.content_margin_left = pad_x
	s.content_margin_right = pad_x
	s.content_margin_top = pad_y
	s.content_margin_bottom = pad_y
	return s


func _style_compact_button(btn: Button) -> void:
	btn.add_theme_font_size_override("font_size", 11)
	var normal := _make_style(Color(0.11, 0.15, 0.21, 0.92), COLOR_BORDER_SUBTLE, 7.0, 3.0, 3)
	var hover := _make_style(Color(0.17, 0.24, 0.33, 0.96), COLOR_BORDER, 7.0, 3.0, 3)
	var pressed := _make_style(Color(0.22, 0.34, 0.44, 0.98), COLOR_ACCENT, 7.0, 3.0, 3)
	btn.add_theme_stylebox_override("normal", normal)
	btn.add_theme_stylebox_override("hover", hover)
	btn.add_theme_stylebox_override("pressed", pressed)
	btn.add_theme_color_override("font_color", COLOR_TEXT)
	btn.add_theme_color_override("font_pressed_color", COLOR_ACCENT)
	btn.add_theme_color_override("font_hover_color", Color.WHITE)


func _make_toggle(text: String, initial: bool, cb: Callable) -> Button:
	var btn := Button.new()
	btn.text = text
	btn.toggle_mode = true
	btn.button_pressed = initial
	_style_compact_button(btn)
	btn.toggled.connect(cb)
	return btn


func _make_action(text: String, cb: Callable) -> Button:
	var btn := Button.new()
	btn.text = text
	_style_compact_button(btn)
	btn.pressed.connect(cb)
	return btn


func _create_collapsible_group(group_id: String, title: String) -> HFlowContainer:
	var card := PanelContainer.new()
	card.mouse_filter = Control.MOUSE_FILTER_STOP
	card.add_theme_stylebox_override("panel", _make_style(COLOR_BG_GROUP, COLOR_BORDER_SUBTLE, 6.0, 4.0, 4))
	_groups_flow.add_child(card)

	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 4)
	card.add_child(v)

	var initially_collapsed: bool = bool(_group_collapsed_pref.get(group_id, false))
	var hdr := Button.new()
	hdr.text = ("%s %s" % ["▸" if initially_collapsed else "▾", title])
	hdr.alignment = HORIZONTAL_ALIGNMENT_LEFT
	hdr.flat = true
	hdr.add_theme_font_size_override("font_size", 11)
	hdr.add_theme_color_override("font_color", COLOR_CYAN)
	hdr.add_theme_color_override("font_hover_color", COLOR_ACCENT)
	hdr.add_theme_color_override("font_pressed_color", COLOR_ACCENT)
	v.add_child(hdr)

	var body := HFlowContainer.new()
	body.add_theme_constant_override("h_separation", 4)
	body.add_theme_constant_override("v_separation", 4)
	body.visible = not initially_collapsed
	v.add_child(body)

	_groups[group_id] = {
		"title": title,
		"header_btn": hdr,
		"body": body,
		"collapsed": initially_collapsed,
	}
	hdr.pressed.connect(func() -> void:
		set_group_collapsed(group_id, not is_group_collapsed(group_id))
	)
	return body


func _build_ui() -> void:
	_root = Control.new()
	_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_root)

	# --- Top Tactical Bar + 4 Collapsible Groups ---
	var top_vbox := VBoxContainer.new()
	top_vbox.anchor_left = 0.0
	top_vbox.anchor_right = 1.0
	top_vbox.anchor_top = 0.0
	top_vbox.anchor_bottom = 0.0
	top_vbox.offset_left = 12.0
	top_vbox.offset_right = -12.0
	top_vbox.offset_top = 12.0
	top_vbox.mouse_filter = Control.MOUSE_FILTER_IGNORE
	top_vbox.add_theme_constant_override("separation", 6)
	_root.add_child(top_vbox)

	_panel = PanelContainer.new()
	_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_panel.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	_panel.add_theme_stylebox_override("panel", _make_style(COLOR_BG, COLOR_BORDER, 10.0, 6.0, 4))
	top_vbox.add_child(_panel)

	var hdr_hbox := HFlowContainer.new()
	hdr_hbox.add_theme_constant_override("h_separation", 12)
	hdr_hbox.add_theme_constant_override("v_separation", 2)
	_panel.add_child(hdr_hbox)

	var title := Label.new()
	title.text = "2D Voxel-Like Template"
	title.add_theme_font_size_override("font_size", 13)
	title.add_theme_color_override("font_color", COLOR_TEXT)
	hdr_hbox.add_child(title)

	_cam_label = Label.new()
	_cam_label.text = "Cam: yaw=0° pitch=42.8° scale=2x | Units: 0 | Trees: 0 | Craters: 0"
	_cam_label.add_theme_font_size_override("font_size", 11)
	_cam_label.add_theme_color_override("font_color", COLOR_TEXT_MUTED)
	hdr_hbox.add_child(_cam_label)

	_status_label = Label.new()
	_status_label.text = ""
	_status_label.add_theme_font_size_override("font_size", 11)
	_status_label.add_theme_color_override("font_color", COLOR_ACCENT)
	hdr_hbox.add_child(_status_label)

	_groups_flow = HFlowContainer.new()
	_groups_flow.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_groups_flow.add_theme_constant_override("h_separation", 6)
	_groups_flow.add_theme_constant_override("v_separation", 6)
	top_vbox.add_child(_groups_flow)

	# Group 1: Display / Presenter
	var g_display: HFlowContainer = _create_collapsible_group("display", "Display/Presenter")
	_map_opt = OptionButton.new()
	_map_opt.custom_minimum_size = Vector2(138.0, 0.0)
	_map_opt.add_theme_font_size_override("font_size", 11)
	_map_opt.item_selected.connect(func(idx: int) -> void:
		if idx >= 0 and idx < _map_names.size():
			map_selected.emit(_map_names[idx])
	)
	g_display.add_child(_map_opt)

	_presenter_opt = OptionButton.new()
	_presenter_opt.custom_minimum_size = Vector2(114.0, 0.0)
	_presenter_opt.add_theme_font_size_override("font_size", 11)
	for i in range(PRESENTER_LABELS.size()):
		_presenter_opt.add_item(PRESENTER_LABELS[i], i)
	_presenter_opt.select(0)
	_presenter_opt.item_selected.connect(func(idx: int) -> void:
		if idx >= 0 and idx < PRESENTER_MODE_NAMES.size():
			presenter_mode_selected.emit(PRESENTER_MODE_NAMES[idx])
	)
	g_display.add_child(_presenter_opt)

	_fow_btn = _make_toggle("FoW", true, func(on: bool) -> void: fow_toggled.emit(on))
	g_display.add_child(_fow_btn)

	_xray_btn = _make_toggle("X-Ray", true, func(on: bool) -> void: xray_toggled.emit(on))
	g_display.add_child(_xray_btn)

	# Group 2: World FX
	var g_world: HFlowContainer = _create_collapsible_group("world_fx", "World FX")
	_water_btn = _make_toggle("Water", false, func(on: bool) -> void: water_toggled.emit(on))
	g_world.add_child(_water_btn)

	_foliage_btn = _make_toggle("Wind", false, func(on: bool) -> void: foliage_toggled.emit(on))
	g_world.add_child(_foliage_btn)

	_rotor_btn = _make_toggle("Rotor", false, func(on: bool) -> void: rotor_toggled.emit(on))
	g_world.add_child(_rotor_btn)

	_beacon_btn = _make_toggle("Beacon+Jet", false, func(on: bool) -> void: beacon_toggled.emit(on))
	g_world.add_child(_beacon_btn)

	_crater_btn = _make_toggle("Crater", false, func(on: bool) -> void: crater_tool_toggled.emit(on))
	g_world.add_child(_crater_btn)

	# Group 3: Tactical v1.7.0
	var g_tac: HFlowContainer = _create_collapsible_group("tactical", "Tactical v1.7.0")
	_searchlight_btn = _make_toggle("Searchlight", false, func(on: bool) -> void: searchlight_toggled.emit(on))
	g_tac.add_child(_searchlight_btn)

	var vpl_lbl := Label.new()
	vpl_lbl.text = "VPL:"
	vpl_lbl.add_theme_font_size_override("font_size", 11)
	vpl_lbl.add_theme_color_override("font_color", COLOR_TEXT_MUTED)
	g_tac.add_child(vpl_lbl)

	_vpl_opt = OptionButton.new()
	_vpl_opt.custom_minimum_size = Vector2(52.0, 0.0)
	_vpl_opt.add_theme_font_size_override("font_size", 11)
	for i in range(VPL_STEP_OPTIONS.size()):
		_vpl_opt.add_item(str(VPL_STEP_OPTIONS[i]), i)
	_vpl_opt.select(0)
	_vpl_opt.item_selected.connect(func(idx: int) -> void:
		if idx >= 0 and idx < VPL_STEP_OPTIONS.size():
			vpl_steps_selected.emit(VPL_STEP_OPTIONS[idx])
	)
	g_tac.add_child(_vpl_opt)

	g_tac.add_child(_make_action("Sonic", func() -> void: sonic_wave_requested.emit()))
	g_tac.add_child(_make_action("Laser", func() -> void: laser_beam_requested.emit()))

	_burrow_btn = _make_toggle("Burrow", false, func(on: bool) -> void: burrow_toggled.emit(on))
	g_tac.add_child(_burrow_btn)

	g_tac.add_child(_make_action("Jumpjet", func() -> void: jumpjet_requested.emit()))
	g_tac.add_child(_make_action("Fire", func() -> void: fire_requested.emit()))

	_vfx_btn = _make_action("VFX", func() -> void: vfx_preset_pressed.emit())
	g_tac.add_child(_vfx_btn)

	# Group 4: Scene I/O
	var g_io: HFlowContainer = _create_collapsible_group("scene_io", "Scene I/O")
	g_io.add_child(_make_action("Save", func() -> void: quicksave_requested.emit()))
	g_io.add_child(_make_action("Load", func() -> void: quickload_requested.emit()))

	_hint_label = Label.new()
	_hint_label.text = "WASD pan · Q/E or MMB orbit · Z/X pitch · Wheel zoom · LMB select · RMB move · Shift+RMB/F fire · K vfx · G wind · H rotor · B beacon"
	_hint_label.add_theme_font_size_override("font_size", 10)
	_hint_label.add_theme_color_override("font_color", Color(0.78, 0.87, 0.96, 0.96))
	_hint_label.add_theme_color_override("font_outline_color", Color(0.03, 0.05, 0.08, 0.94))
	_hint_label.add_theme_constant_override("outline_size", 3)
	_hint_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	top_vbox.add_child(_hint_label)

	# --- Bottom-Left Selected Unit Status Card ---
	_unit_card = PanelContainer.new()
	_unit_card.anchor_left = 0.0
	_unit_card.anchor_right = 0.0
	_unit_card.anchor_top = 1.0
	_unit_card.anchor_bottom = 1.0
	_unit_card.offset_left = 12.0
	_unit_card.offset_bottom = -12.0
	_unit_card.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_unit_card.custom_minimum_size = Vector2(224.0, 0.0)
	_unit_card.mouse_filter = Control.MOUSE_FILTER_STOP
	_unit_card.add_theme_stylebox_override("panel", _make_style(COLOR_BG, COLOR_BORDER, 10.0, 7.0, 4))
	_root.add_child(_unit_card)

	var card_v := VBoxContainer.new()
	card_v.add_theme_constant_override("separation", 2)
	_unit_card.add_child(card_v)

	var card_hdr := Label.new()
	card_hdr.text = "SELECTED UNIT"
	card_hdr.add_theme_font_size_override("font_size", 10)
	card_hdr.add_theme_color_override("font_color", COLOR_CYAN)
	card_v.add_child(card_hdr)

	_unit_title_lbl = Label.new()
	_unit_title_lbl.add_theme_font_size_override("font_size", 12)
	_unit_title_lbl.add_theme_color_override("font_color", COLOR_TEXT)
	card_v.add_child(_unit_title_lbl)

	_unit_pos_lbl = Label.new()
	_unit_pos_lbl.add_theme_font_size_override("font_size", 11)
	_unit_pos_lbl.add_theme_color_override("font_color", COLOR_TEXT_MUTED)
	card_v.add_child(_unit_pos_lbl)

	_unit_alt_lbl = Label.new()
	_unit_alt_lbl.add_theme_font_size_override("font_size", 11)
	_unit_alt_lbl.add_theme_color_override("font_color", COLOR_TEXT_MUTED)
	card_v.add_child(_unit_alt_lbl)

	_unit_burrow_lbl = Label.new()
	_unit_burrow_lbl.add_theme_font_size_override("font_size", 11)
	_unit_burrow_lbl.add_theme_color_override("font_color", COLOR_TEXT_MUTED)
	card_v.add_child(_unit_burrow_lbl)

	_unit_override_lbl = Label.new()
	_unit_override_lbl.add_theme_font_size_override("font_size", 11)
	_unit_override_lbl.add_theme_color_override("font_color", COLOR_ACCENT)
	card_v.add_child(_unit_override_lbl)

	# --- Bottom-Right Interactive Minimap (168x168) ---
	_minimap_panel = PanelContainer.new()
	_minimap_panel.anchor_left = 1.0
	_minimap_panel.anchor_right = 1.0
	_minimap_panel.anchor_top = 1.0
	_minimap_panel.anchor_bottom = 1.0
	_minimap_panel.offset_right = -12.0
	_minimap_panel.offset_bottom = -12.0
	_minimap_panel.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	_minimap_panel.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_minimap_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_minimap_panel.add_theme_stylebox_override("panel", _make_style(COLOR_BG, COLOR_BORDER, 6.0, 6.0, 4))
	_root.add_child(_minimap_panel)

	var mm_v := VBoxContainer.new()
	mm_v.add_theme_constant_override("separation", 3)
	_minimap_panel.add_child(mm_v)

	var mm_hdr := Label.new()
	mm_hdr.text = "MINIMAP · LMB PAN"
	mm_hdr.add_theme_font_size_override("font_size", 10)
	mm_hdr.add_theme_color_override("font_color", COLOR_CYAN)
	mm_v.add_child(mm_hdr)

	_minimap_canvas = _MinimapCanvas.new()
	_minimap_canvas.pan_requested.connect(func(world_xy: Vector2) -> void:
		minimap_pan_requested.emit(world_xy)
	)
	mm_v.add_child(_minimap_canvas)

	if _minimap_tex != null:
		_minimap_canvas.set_terrain_texture(_minimap_tex, _minimap_bounds_half)
	if _map_names.size() > 0:
		setup_maps(_map_names, _map_names[0])
	update_selected_unit_card(_pending_unit_info)


func set_group_collapsed(group_id: String, collapsed: bool) -> void:
	_group_collapsed_pref[group_id] = collapsed
	if not _groups.has(group_id):
		return
	var entry: Dictionary = _groups[group_id] as Dictionary
	entry["collapsed"] = collapsed
	_groups[group_id] = entry
	var body: Control = entry.get("body", null) as Control
	if body != null and is_instance_valid(body):
		body.visible = not collapsed
	var hdr: Button = entry.get("header_btn", null) as Button
	if hdr != null and is_instance_valid(hdr):
		hdr.text = "%s %s" % ["▸" if collapsed else "▾", str(entry.get("title", group_id))]


func is_group_collapsed(group_id: String) -> bool:
	if _groups.has(group_id):
		return bool((_groups[group_id] as Dictionary).get("collapsed", false))
	return bool(_group_collapsed_pref.get(group_id, false))


func update_status(
	yaw_deg: float,
	pitch_deg: float,
	pixel_scale: float,
	unit_count: int,
	tree_count: int,
	crater_count: int,
	selected_count: int = 0
) -> void:
	if _cam_label == null:
		return
	_cam_label.text = "Cam: yaw=%.0f° pitch=%.1f° scale=%.0fx | Units: %d (%d sel) | Trees: %d | Craters: %d" % [
		yaw_deg,
		pitch_deg,
		pixel_scale,
		unit_count,
		selected_count,
		tree_count,
		crater_count,
	]


func update_selected_unit_card(info: Dictionary) -> void:
	_pending_unit_info = info.duplicate() if info != null else {}
	if _unit_title_lbl == null:
		return
	var has_sel: bool = bool(_pending_unit_info.get("has_selection", false))
	var sel_cnt: int = int(_pending_unit_info.get("selected_count", 0))
	if not has_sel or sel_cnt <= 0:
		_unit_title_lbl.text = "No unit selected"
		_unit_pos_lbl.text = "Pos: (-, -)"
		_unit_alt_lbl.text = "AGL: 0.0 vox"
		_unit_burrow_lbl.text = "Burrow: SURFACE (clip_z 0.0)"
		_unit_override_lbl.text = "Override: NONE"
		return
	var uid: String = str(_pending_unit_info.get("id", "unknown"))
	var kind_s: String = str(_pending_unit_info.get("kind", "unit")).to_upper()
	if sel_cnt > 1:
		_unit_title_lbl.text = "%d selected · %s [%s]" % [sel_cnt, uid, kind_s]
	else:
		_unit_title_lbl.text = "%s [%s]" % [uid, kind_s]
	var wxy_v: Variant = _pending_unit_info.get("world_xy", Vector2.ZERO)
	var wxy: Vector2 = wxy_v as Vector2 if wxy_v is Vector2 else Vector2.ZERO
	var alt_vox: float = float(_pending_unit_info.get("altitude_vox", 0.0))
	var b_state: String = str(_pending_unit_info.get("burrow_state", "SURFACE"))
	var clip_z: float = float(_pending_unit_info.get("clip_z_offset", 0.0))
	var ov_name: String = str(_pending_unit_info.get("override_name", "NONE"))
	if ov_name.is_empty():
		ov_name = "NONE"
	_unit_pos_lbl.text = "Pos: (%.0f, %.0f)" % [wxy.x, wxy.y]
	_unit_alt_lbl.text = "AGL: %.1f vox" % alt_vox
	_unit_burrow_lbl.text = "Burrow: %s (clip_z %.1f)" % [b_state, clip_z]
	_unit_override_lbl.text = "Override: %s" % ov_name


func setup_minimap_terrain(img: Image, bounds_half: Vector2) -> void:
	if img == null or img.is_empty():
		clear_minimap_texture()
		return
	_minimap_bounds_half = Vector2(
		maxf(16.0, absf(bounds_half.x) if is_finite(bounds_half.x) else 512.0),
		maxf(16.0, absf(bounds_half.y) if is_finite(bounds_half.y) else 512.0)
	)
	if (
		_minimap_tex != null
		and _minimap_tex.get_width() == img.get_width()
		and _minimap_tex.get_height() == img.get_height()
		and _minimap_tex.get_format() == img.get_format()
	):
		_minimap_tex.update(img)
	else:
		_minimap_tex = ImageTexture.create_from_image(img)
	if _minimap_canvas != null and is_instance_valid(_minimap_canvas):
		_minimap_canvas.set_terrain_texture(_minimap_tex, _minimap_bounds_half)


func update_minimap(snapshot: Dictionary) -> void:
	if _minimap_canvas != null and is_instance_valid(_minimap_canvas):
		_minimap_canvas.set_snapshot(snapshot)


func sync_fow_button(enabled: bool) -> void:
	if _fow_btn != null:
		_fow_btn.set_pressed_no_signal(enabled)


func sync_xray_button(enabled: bool) -> void:
	if _xray_btn != null:
		_xray_btn.set_pressed_no_signal(enabled)


func sync_water_button(enabled: bool) -> void:
	if _water_btn != null:
		_water_btn.set_pressed_no_signal(enabled)


func sync_foliage_button(enabled: bool) -> void:
	if _foliage_btn != null:
		_foliage_btn.set_pressed_no_signal(enabled)


func sync_rotor_button(enabled: bool) -> void:
	if _rotor_btn != null:
		_rotor_btn.set_pressed_no_signal(enabled)


func sync_beacon_button(enabled: bool) -> void:
	if _beacon_btn != null:
		_beacon_btn.set_pressed_no_signal(enabled)


func sync_crater_tool_button(enabled: bool) -> void:
	if _crater_btn != null:
		_crater_btn.set_pressed_no_signal(enabled)


func sync_presenter_mode(mode_int: int) -> void:
	if _presenter_opt == null:
		return
	var idx: int = clampi(mode_int, 0, PRESENTER_LABELS.size() - 1)
	_presenter_opt.select(idx)


func sync_searchlight_button(enabled: bool) -> void:
	if _searchlight_btn != null:
		_searchlight_btn.set_pressed_no_signal(enabled)


func sync_vpl_steps(steps: int) -> void:
	if _vpl_opt == null:
		return
	var best_idx: int = 0
	var best_diff: int = 1000000
	for i in range(VPL_STEP_OPTIONS.size()):
		var d: int = absi(VPL_STEP_OPTIONS[i] - steps)
		if d < best_diff:
			best_diff = d
			best_idx = i
	_vpl_opt.select(best_idx)


func sync_burrow_button(enabled: bool) -> void:
	if _burrow_btn != null:
		_burrow_btn.set_pressed_no_signal(enabled)


func sync_map_selector(map_name: String) -> void:
	if _map_opt == null:
		return
	for i in range(_map_names.size()):
		if _map_names[i] == map_name:
			_map_opt.select(i)
			return


func set_status_message(msg: String) -> void:
	if _status_label != null:
		_status_label.text = msg
