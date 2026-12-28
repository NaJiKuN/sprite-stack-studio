@tool
extends Control

## VoxelStack Studio v1.5.6 — Match Lobby & Replay Browser Overlay (`RtsMatchLobby.gd`)
##
## Lightweight dark tactical Canvas UI (+0 World DC) with two tabs:
##   1. New Skirmish — mode, factions, map selector (all 5 maps), Launch / Close
##   2. Replays & Snapshots — save bundle, refresh list, load .vsrs, play .vsrj

signal launch_match_requested(factions: Array, map_path: String, autopilot: bool)
signal save_replay_requested(tag: String)
signal load_snapshot_requested(stem: String)
signal play_replay_requested(stem: String)
signal close_requested()

const MAPS: Array[Dictionary] = [
	{"id": "skirmish_valley", "name": "Skirmish Valley", "path": "res://rts_template/maps/skirmish_valley.vsmap.json"},
	{"id": "desert_canyon", "name": "Desert Canyon", "path": "res://rts_template/maps/desert_canyon.vsmap.json"},
	{"id": "arctic_ridge", "name": "Arctic Ridge", "path": "res://rts_template/maps/arctic_ridge.vsmap.json"},
	{"id": "archipelago_straits", "name": "Archipelago Straits", "path": "res://rts_template/maps/archipelago_straits.vsmap.json"},
	{"id": "urban_ruins", "name": "Urban Ruins", "path": "res://rts_template/maps/urban_ruins.vsmap.json"},
]

const FACTIONS: Array[String] = ["vanguard", "synapse", "nomad"]
const FACTION_LABELS: Array[String] = ["Vanguard", "Synapse", "Nomad"]

const MODE_1V1 := 0
const MODE_3FFA := 1
const MODE_AI_VS_AI := 2

var _tabs: TabContainer = null
var _mode_opt: OptionButton = null
var _p0_opt: OptionButton = null
var _p1_opt: OptionButton = null
var _p2_opt: OptionButton = null
var _map_opt: OptionButton = null
var _summary_label: Label = null
var _tag_edit: LineEdit = null
var _replay_list_box: VBoxContainer = null
var _feedback_label: Label = null
var _built: bool = false


func _ready() -> void:
	_ensure_ui()


func _make_panel_style(bg: Color, border: Color, border_w: int = 1, radius: int = 4) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.border_color = border
	sb.set_border_width_all(border_w)
	sb.set_corner_radius_all(radius)
	sb.set_content_margin_all(12.0)
	return sb


func _ensure_ui() -> void:
	if _built:
		return
	_built = true
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP

	var backdrop := ColorRect.new()
	backdrop.color = Color(0.03, 0.05, 0.08, 0.80)
	backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(backdrop)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(center)

	var panel := PanelContainer.new()
	panel.custom_minimum_size = Vector2(740.0, 490.0)
	panel.add_theme_stylebox_override("panel", _make_panel_style(Color(0.07, 0.09, 0.13, 0.97), Color(0.24, 0.42, 0.62, 0.90), 2, 6))
	center.add_child(panel)

	var root_vbox := VBoxContainer.new()
	root_vbox.add_theme_constant_override("separation", 8)
	panel.add_child(root_vbox)

	var header := HBoxContainer.new()
	root_vbox.add_child(header)

	var title := Label.new()
	title.text = "VOXELSTACK MATCH LOBBY"
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.add_theme_font_size_override("font_size", 18)
	title.add_theme_color_override("font_color", Color(0.86, 0.93, 1.0))
	header.add_child(title)

	var close_top := Button.new()
	close_top.text = "Close (L)"
	close_top.pressed.connect(func() -> void: close_requested.emit())
	header.add_child(close_top)

	_tabs = TabContainer.new()
	_tabs.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root_vbox.add_child(_tabs)

	_build_new_skirmish_tab()
	_build_replays_tab()

	_feedback_label = Label.new()
	_feedback_label.text = ""
	_feedback_label.add_theme_color_override("font_color", Color(0.66, 0.86, 0.72))
	root_vbox.add_child(_feedback_label)

	_sync_mode_state()


func _build_new_skirmish_tab() -> void:
	var tab := VBoxContainer.new()
	tab.name = "New Skirmish"
	tab.add_theme_constant_override("separation", 10)
	_tabs.add_child(tab)

	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 16)
	grid.add_theme_constant_override("v_separation", 8)
	tab.add_child(grid)

	var mode_lbl := Label.new()
	mode_lbl.text = "Mode"
	grid.add_child(mode_lbl)
	_mode_opt = OptionButton.new()
	_mode_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_mode_opt.add_item("1v1", MODE_1V1)
	_mode_opt.add_item("3-FFA", MODE_3FFA)
	_mode_opt.add_item("Autopilot AI vs AI", MODE_AI_VS_AI)
	_mode_opt.item_selected.connect(func(_idx: int) -> void: _sync_mode_state())
	grid.add_child(_mode_opt)

	var p0_lbl := Label.new()
	p0_lbl.text = "Player Faction"
	grid.add_child(p0_lbl)
	_p0_opt = _make_faction_option(0)
	grid.add_child(_p0_opt)

	var p1_lbl := Label.new()
	p1_lbl.text = "Opponent 1"
	grid.add_child(p1_lbl)
	_p1_opt = _make_faction_option(1)
	grid.add_child(_p1_opt)

	var p2_lbl := Label.new()
	p2_lbl.text = "Opponent 2 (3-FFA)"
	grid.add_child(p2_lbl)
	_p2_opt = _make_faction_option(2)
	grid.add_child(_p2_opt)

	var map_lbl := Label.new()
	map_lbl.text = "Map"
	grid.add_child(map_lbl)
	_map_opt = OptionButton.new()
	_map_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	for i in range(MAPS.size()):
		var md: Dictionary = MAPS[i]
		_map_opt.add_item("%s  (%s)" % [str(md["name"]), str(md["path"])], i)
	_map_opt.select(0)
	_map_opt.item_selected.connect(func(_idx: int) -> void: _update_summary())
	grid.add_child(_map_opt)

	_summary_label = Label.new()
	_summary_label.add_theme_color_override("font_color", Color(0.74, 0.80, 0.88))
	_summary_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	tab.add_child(_summary_label)

	var spacer := Control.new()
	spacer.size_flags_vertical = Control.SIZE_EXPAND_FILL
	tab.add_child(spacer)

	var btn_row := HBoxContainer.new()
	btn_row.add_theme_constant_override("separation", 12)
	tab.add_child(btn_row)

	var launch_btn := Button.new()
	launch_btn.text = "Launch Match"
	launch_btn.custom_minimum_size = Vector2(160.0, 36.0)
	launch_btn.pressed.connect(_on_launch_pressed)
	btn_row.add_child(launch_btn)

	var close_btn := Button.new()
	close_btn.text = "Close / Resume"
	close_btn.custom_minimum_size = Vector2(140.0, 36.0)
	close_btn.pressed.connect(func() -> void: close_requested.emit())
	btn_row.add_child(close_btn)


func _build_replays_tab() -> void:
	var tab := VBoxContainer.new()
	tab.name = "Replays & Snapshots"
	tab.add_theme_constant_override("separation", 8)
	_tabs.add_child(tab)

	var top_bar := HBoxContainer.new()
	top_bar.add_theme_constant_override("separation", 8)
	tab.add_child(top_bar)

	_tag_edit = LineEdit.new()
	_tag_edit.placeholder_text = "Optional tag (e.g. canyon_push)"
	_tag_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	top_bar.add_child(_tag_edit)

	var save_btn := Button.new()
	save_btn.text = "Save Current Match"
	save_btn.pressed.connect(func() -> void:
		save_replay_requested.emit(_tag_edit.text.strip_edges() if _tag_edit != null else "")
	)
	top_bar.add_child(save_btn)

	var refresh_btn := Button.new()
	refresh_btn.text = "Refresh"
	refresh_btn.pressed.connect(func() -> void:
		# Request parent to refresh or simply keep UI reactive; root hooks save/open
		if get_parent() != null and get_parent().has_method("list_saved_replays"):
			refresh_replays(get_parent().call("list_saved_replays"))
	)
	top_bar.add_child(refresh_btn)

	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	tab.add_child(scroll)

	_replay_list_box = VBoxContainer.new()
	_replay_list_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_replay_list_box.add_theme_constant_override("separation", 6)
	scroll.add_child(_replay_list_box)


func _make_faction_option(default_idx: int) -> OptionButton:
	var opt := OptionButton.new()
	opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	for i in range(FACTIONS.size()):
		opt.add_item("%s (%s)" % [FACTION_LABELS[i], FACTIONS[i]], i)
	opt.select(clampi(default_idx, 0, FACTIONS.size() - 1))
	opt.item_selected.connect(func(_idx: int) -> void: _update_summary())
	return opt


func _sync_mode_state() -> void:
	if _mode_opt == null or _p2_opt == null:
		return
	var mode_id: int = _mode_opt.get_selected_id()
	_p2_opt.disabled = (mode_id != MODE_3FFA)
	_update_summary()


func _selected_factions() -> Array[String]:
	var f0: String = FACTIONS[clampi(_p0_opt.selected, 0, FACTIONS.size() - 1)]
	var f1: String = FACTIONS[clampi(_p1_opt.selected, 0, FACTIONS.size() - 1)]
	if _mode_opt.get_selected_id() == MODE_3FFA:
		var f2: String = FACTIONS[clampi(_p2_opt.selected, 0, FACTIONS.size() - 1)]
		return [f0, f1, f2]
	return [f0, f1]


func _selected_map_path() -> String:
	var idx: int = clampi(_map_opt.selected, 0, MAPS.size() - 1)
	return str(MAPS[idx]["path"])


func _update_summary() -> void:
	if _summary_label == null:
		return
	var facs: Array[String] = _selected_factions()
	var mp: String = _selected_map_path()
	var mode_str: String = "Autopilot AI vs AI" if _mode_opt.get_selected_id() == MODE_AI_VS_AI else ("3-FFA" if facs.size() == 3 else "1v1")
	_summary_label.text = "%s: %s  |  Map: %s" % [mode_str, " vs ".join(PackedStringArray(facs)), mp]


func _on_launch_pressed() -> void:
	var facs: Array[String] = _selected_factions()
	var mp: String = _selected_map_path()
	var auto_on: bool = (_mode_opt.get_selected_id() == MODE_AI_VS_AI)
	launch_match_requested.emit(facs, mp, auto_on)


func set_feedback(msg: String) -> void:
	_ensure_ui()
	if _feedback_label != null:
		_feedback_label.text = msg


func open_lobby(replays: Array[Dictionary] = []) -> void:
	_ensure_ui()
	visible = true
	refresh_replays(replays)


func refresh_replays(replays: Array[Dictionary]) -> void:
	_ensure_ui()
	if _replay_list_box == null:
		return
	for ch in _replay_list_box.get_children():
		_replay_list_box.remove_child(ch)
		ch.queue_free()

	if replays.is_empty():
		var empty_lbl := Label.new()
		empty_lbl.text = "No saved replays or snapshots found yet."
		empty_lbl.add_theme_color_override("font_color", Color(0.62, 0.68, 0.76))
		_replay_list_box.add_child(empty_lbl)
		return

	for item in replays:
		var stem: String = str(item.get("stem", ""))
		if stem.is_empty():
			continue
		var map_p: String = str(item.get("map_path", ""))
		var map_short: String = map_p.get_file().replace(".vsmap.json", "") if not map_p.is_empty() else "unknown"
		var fac_arr: Array = item.get("factions", []) if item.get("factions") is Array else []
		var fac_str: PackedStringArray = PackedStringArray()
		for fv in fac_arr:
			fac_str.append(str(fv))
		var ticks: int = int(item.get("sim_tick", 0))
		var hash_short: String = str(item.get("lockstep_hash", "")).substr(0, 8)
		var has_vsrs: bool = bool(item.get("has_vsrs", false))
		var has_vsrj: bool = bool(item.get("has_vsrj", false))

		var row_panel := PanelContainer.new()
		row_panel.add_theme_stylebox_override("panel", _make_panel_style(Color(0.10, 0.13, 0.18, 0.95), Color(0.20, 0.30, 0.44, 0.85), 1, 4))
		_replay_list_box.add_child(row_panel)

		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 8)
		row_panel.add_child(row)

		var info := Label.new()
		info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		info.text = "%s  |  %s  |  %s  |  T=%d  |  #%s" % [
			stem,
			map_short,
			",".join(fac_str) if not fac_str.is_empty() else "legacy",
			ticks,
			hash_short if not hash_short.is_empty() else "00000000",
		]
		row.add_child(info)

		var load_btn := Button.new()
		load_btn.text = "Load Snapshot (.vsrs)"
		load_btn.disabled = not has_vsrs
		load_btn.pressed.connect(func() -> void: load_snapshot_requested.emit(stem))
		row.add_child(load_btn)

		var play_btn := Button.new()
		play_btn.text = "Play Replay (.vsrj)"
		play_btn.disabled = not has_vsrj
		play_btn.pressed.connect(func() -> void: play_replay_requested.emit(stem))
		row.add_child(play_btn)


func configure_and_launch(factions: Array, map_path: String, autopilot: bool) -> void:
	_ensure_ui()
	var clean_facs: Array[String] = []
	for f in factions:
		clean_facs.append(str(f))
	if clean_facs.size() >= 3:
		_mode_opt.select(MODE_3FFA)
	elif autopilot:
		_mode_opt.select(MODE_AI_VS_AI)
	else:
		_mode_opt.select(MODE_1V1)

	if clean_facs.size() >= 1:
		var i0: int = FACTIONS.find(clean_facs[0])
		if i0 >= 0: _p0_opt.select(i0)
	if clean_facs.size() >= 2:
		var i1: int = FACTIONS.find(clean_facs[1])
		if i1 >= 0: _p1_opt.select(i1)
	if clean_facs.size() >= 3:
		var i2: int = FACTIONS.find(clean_facs[2])
		if i2 >= 0: _p2_opt.select(i2)

	for mi in range(MAPS.size()):
		if str(MAPS[mi]["path"]) == map_path or str(MAPS[mi]["id"]) == map_path:
			_map_opt.select(mi)
			break

	_sync_mode_state()
	launch_match_requested.emit(clean_facs if not clean_facs.is_empty() else _selected_factions(), map_path, autopilot)
