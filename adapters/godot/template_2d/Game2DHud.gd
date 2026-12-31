extends CanvasLayer

## 2D Voxel-Like Starter Template — Lightweight Tactical HUD.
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

var _root: Control = null
var _panel: PanelContainer = null
var _cam_label: Label = null
var _hint_label: Label = null
var _status_label: Label = null
var _fow_btn: Button = null
var _xray_btn: Button = null
var _water_btn: Button = null
var _foliage_btn: Button = null
var _rotor_btn: Button = null
var _beacon_btn: Button = null
var _crater_btn: Button = null
var _vfx_btn: Button = null
var _map_opt: OptionButton = null
var _map_names: PackedStringArray = PackedStringArray()


func _ready() -> void:
	layer = 10
	_build_ui()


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


func _build_ui() -> void:
	_root = Control.new()
	_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_root)

	_panel = PanelContainer.new()
	_panel.position = Vector2(12.0, 12.0)
	_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.06, 0.08, 0.11, 0.84)
	style.border_color = Color(0.28, 0.42, 0.56, 0.90)
	style.set_border_width_all(1)
	style.set_corner_radius_all(4)
	style.content_margin_left = 10.0
	style.content_margin_right = 10.0
	style.content_margin_top = 8.0
	style.content_margin_bottom = 8.0
	_panel.add_theme_stylebox_override("panel", style)
	_root.add_child(_panel)

	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 5)
	_panel.add_child(vbox)

	var title := Label.new()
	title.text = "2D Voxel-Like Starter Template"
	title.add_theme_font_size_override("font_size", 14)
	title.add_theme_color_override("font_color", Color(0.92, 0.96, 1.0, 1.0))
	vbox.add_child(title)

	_cam_label = Label.new()
	_cam_label.text = "Cam: yaw=0° pitch=42.8° scale=2x | Units: 0 | Trees: 0 | Craters: 0"
	_cam_label.add_theme_font_size_override("font_size", 12)
	_cam_label.add_theme_color_override("font_color", Color(0.76, 0.86, 0.96, 1.0))
	vbox.add_child(_cam_label)

	var row1 := HBoxContainer.new()
	row1.add_theme_constant_override("separation", 6)
	vbox.add_child(row1)

	_fow_btn = Button.new()
	_fow_btn.text = "Fog of War"
	_fow_btn.toggle_mode = true
	_fow_btn.button_pressed = true
	_fow_btn.toggled.connect(func(on: bool) -> void: fow_toggled.emit(on))
	row1.add_child(_fow_btn)

	_xray_btn = Button.new()
	_xray_btn.text = "X-Ray"
	_xray_btn.toggle_mode = true
	_xray_btn.button_pressed = true
	_xray_btn.toggled.connect(func(on: bool) -> void: xray_toggled.emit(on))
	row1.add_child(_xray_btn)

	_water_btn = Button.new()
	_water_btn.text = "[V] Water FX"
	_water_btn.toggle_mode = true
	_water_btn.button_pressed = false
	_water_btn.toggled.connect(func(on: bool) -> void: water_toggled.emit(on))
	row1.add_child(_water_btn)

	_foliage_btn = Button.new()
	_foliage_btn.text = "[G] Wind/Grass"
	_foliage_btn.toggle_mode = true
	_foliage_btn.button_pressed = false
	_foliage_btn.toggled.connect(func(on: bool) -> void: foliage_toggled.emit(on))
	row1.add_child(_foliage_btn)

	_rotor_btn = Button.new()
	_rotor_btn.text = "[H] Rotor Hover"
	_rotor_btn.toggle_mode = true
	_rotor_btn.button_pressed = false
	_rotor_btn.toggled.connect(func(on: bool) -> void: rotor_toggled.emit(on))
	row1.add_child(_rotor_btn)

	_beacon_btn = Button.new()
	_beacon_btn.text = "[B] Beacon/Jet"
	_beacon_btn.toggle_mode = true
	_beacon_btn.button_pressed = false
	_beacon_btn.toggled.connect(func(on: bool) -> void: beacon_toggled.emit(on))
	row1.add_child(_beacon_btn)

	_crater_btn = Button.new()
	_crater_btn.text = "Crater Tool"
	_crater_btn.toggle_mode = true
	_crater_btn.button_pressed = false
	_crater_btn.toggled.connect(func(on: bool) -> void: crater_tool_toggled.emit(on))
	row1.add_child(_crater_btn)

	var row2 := HBoxContainer.new()
	row2.add_theme_constant_override("separation", 6)
	vbox.add_child(row2)

	var map_lbl := Label.new()
	map_lbl.text = "Map:"
	map_lbl.add_theme_font_size_override("font_size", 12)
	row2.add_child(map_lbl)

	_map_opt = OptionButton.new()
	_map_opt.custom_minimum_size = Vector2(165.0, 0.0)
	_map_opt.item_selected.connect(func(idx: int) -> void:
		if idx >= 0 and idx < _map_names.size():
			map_selected.emit(_map_names[idx])
	)
	row2.add_child(_map_opt)

	var fire_btn := Button.new()
	fire_btn.text = "Fire (F)"
	fire_btn.pressed.connect(func() -> void: fire_requested.emit())
	row2.add_child(fire_btn)

	_vfx_btn = Button.new()
	_vfx_btn.text = "[K] VFX"
	_vfx_btn.pressed.connect(func() -> void: vfx_preset_pressed.emit())
	row2.add_child(_vfx_btn)

	var save_btn := Button.new()
	save_btn.text = "Save (F5)"
	save_btn.pressed.connect(func() -> void: quicksave_requested.emit())
	row2.add_child(save_btn)

	var load_btn := Button.new()
	load_btn.text = "Load (F9)"
	load_btn.pressed.connect(func() -> void: quickload_requested.emit())
	row2.add_child(load_btn)

	_hint_label = Label.new()
	_hint_label.text = "WASD pan · Q/E or MMB orbit · Z/X pitch · Wheel zoom · LMB select · RMB move · Shift+RMB/F fire · K vfx · G wind/grass · H rotor · B beacon/jet"
	_hint_label.add_theme_font_size_override("font_size", 11)
	_hint_label.add_theme_color_override("font_color", Color(0.62, 0.72, 0.82, 0.92))
	vbox.add_child(_hint_label)

	_status_label = Label.new()
	_status_label.text = ""
	_status_label.add_theme_font_size_override("font_size", 11)
	_status_label.add_theme_color_override("font_color", Color(0.95, 0.84, 0.48, 0.95))
	vbox.add_child(_status_label)

	if _map_names.size() > 0:
		setup_maps(_map_names, _map_names[0])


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
