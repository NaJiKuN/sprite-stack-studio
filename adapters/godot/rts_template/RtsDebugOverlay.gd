@tool
class_name RtsDebugOverlay
extends Control

## VoxelStack Studio v1.5.3 — F1–F6 Tactical Spatial Debug Overlay (`RtsDebugOverlay.gd`)
##
## - `visible = false` by default (`+0` Draw Calls, zero pixel drift on golden showcases).
## - Layers F1–F6:
##     F1 (bit 0): Q10-FIM flow vectors & dirty 16x16 sector boundaries
##     F2 (bit 1): 3D FOW visibility & explored frontier cells
##     F3 (bit 2): Q10-CBO blast pressure, vectors & confinement cells
##     F4 (bit 3): Q10-VSC shadow concealment, bridge canopy & sunbeam breach
##     F5 (bit 4): Q10-ACL velocity avoidance / bridge span_dir / pier_blocked_u8
##     F6 (bit 5): Live telemetry readout (Credits / AI / Autopilot / Tick / Hash / Audio)
## - All world positions projected strictly via `rig.world_to_screen(pos_vs)`.

const LAYER_FIM := 1
const LAYER_FOW := 2
const LAYER_CBO := 3
const LAYER_VSC := 4
const LAYER_ACL := 5
const LAYER_METRICS := 6

var rig: Control = null
var sim: RefCounted = null
var audio_bus: Node = null
var autopilot_enabled: bool = false
var ai_phases: PackedInt32Array = PackedInt32Array([0, 0])
var active_layers: int = 0
var consume_f5_key: bool = true


func _init() -> void:
	visible = false


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	visible = (active_layers != 0)


func bind_context(p_rig: Control, p_sim: RefCounted, p_audio: Node = null) -> void:
	rig = p_rig
	sim = p_sim
	audio_bus = p_audio


func set_runtime_status(p_autopilot: bool, p_ai_phases: PackedInt32Array = PackedInt32Array()) -> void:
	autopilot_enabled = p_autopilot
	if not p_ai_phases.is_empty():
		ai_phases = p_ai_phases
	if visible and is_layer_active(LAYER_METRICS):
		queue_redraw()


func is_layer_active(layer_id: int) -> bool:
	if layer_id < 1 or layer_id > 6:
		return false
	return (active_layers & (1 << (layer_id - 1))) != 0


func set_layer_active(layer_id: int, enabled: bool) -> void:
	if layer_id < 1 or layer_id > 6:
		return
	var bit: int = 1 << (layer_id - 1)
	if enabled:
		active_layers |= bit
	else:
		active_layers &= ~bit
	visible = (active_layers != 0)
	if visible:
		queue_redraw()


func toggle_layer(layer_id: int) -> bool:
	var next_on: bool = not is_layer_active(layer_id)
	set_layer_active(layer_id, next_on)
	return next_on


func clear_layers() -> void:
	active_layers = 0
	visible = false


func _unhandled_input(event: InputEvent) -> void:
	if not (event is InputEventKey):
		return
	var ke := event as InputEventKey
	if not ke.pressed or ke.echo:
		return
	var p = get_parent()
	if p != null and p.get("lobby") is Control and (p.get("lobby") as Control).visible:
		return
	var layer_hit: int = 0
	match ke.keycode:
		KEY_F1:
			layer_hit = LAYER_FIM
		KEY_F2:
			layer_hit = LAYER_FOW
		KEY_F3:
			layer_hit = LAYER_CBO
		KEY_F4:
			layer_hit = LAYER_VSC
		KEY_F5:
			if consume_f5_key or ke.shift_pressed:
				layer_hit = LAYER_ACL
		KEY_F6:
			layer_hit = LAYER_METRICS
		KEY_F7:
			layer_hit = LAYER_ACL
	if layer_hit > 0:
		toggle_layer(layer_hit)
		var vp: Viewport = get_viewport()
		if vp != null:
			vp.set_input_as_handled()


func _cell_to_world_vs(flow: RefCounted, gx: int, gy: int, z_q10: int) -> Vector3:
	var cw: int = int(flow.get("cw"))
	var cd: int = int(flow.get("cd"))
	var cq: int = int(flow.get("cell_q10"))
	var hw: int = int(flow.get("half_w_q10"))
	var hd: int = int(flow.get("half_d_q10"))
	var wx_q10: int = -hw + gx * cq + (cq >> 1)
	var wy_q10: int = -hd + gy * cq + (cq >> 1)
	return Vector3(float(wx_q10) / 1024.0, float(wy_q10) / 1024.0, float(z_q10) / 1024.0)


func _on_screen(p: Vector2, vp_sz: Vector2) -> bool:
	return p.x >= -24.0 and p.y >= -24.0 and p.x <= vp_sz.x + 24.0 and p.y <= vp_sz.y + 24.0


func _draw() -> void:
	if not visible or active_layers == 0 or not is_instance_valid(rig) or sim == null or not is_instance_valid(sim):
		return
	var flow: RefCounted = sim.get("flow")
	if flow == null or not is_instance_valid(flow):
		return
	var vp_sz: Vector2 = size if size.x > 1.0 else Vector2(1280.0, 720.0)
	var font: Font = ThemeDB.fallback_font
	var cw: int = int(flow.get("cw"))
	var cd: int = int(flow.get("cd"))
	var cell_h: PackedInt32Array = flow.get("cell_h_q10")

	if is_layer_active(LAYER_FIM):
		_draw_fim_layer(flow, cw, cd, cell_h, vp_sz)
	if is_layer_active(LAYER_FOW):
		_draw_fow_layer(flow, cw, cd, cell_h, vp_sz)
	if is_layer_active(LAYER_CBO):
		_draw_cbo_layer(flow, cw, cd, cell_h, vp_sz)
	if is_layer_active(LAYER_VSC):
		_draw_vsc_layer(flow, cw, cd, cell_h, vp_sz)
	if is_layer_active(LAYER_ACL):
		_draw_acl_layer(flow, cw, cd, cell_h, vp_sz, font)
	if is_layer_active(LAYER_METRICS):
		_draw_metrics_panel(flow, vp_sz, font)


func _draw_fim_layer(flow: RefCounted, cw: int, cd: int, cell_h: PackedInt32Array, vp_sz: Vector2) -> void:
	var dirty_mask: int = int(flow.get("dirty_sector_mask_u64"))
	var cq: int = int(flow.get("cell_q10"))
	var hw: int = int(flow.get("half_w_q10"))
	var hd: int = int(flow.get("half_d_q10"))
	var sec_w: int = 16 * cq
	for sy in range(8):
		for sx in range(8):
			var sidx: int = sy * 8 + sx
			var is_dirty: bool = ((dirty_mask >> sidx) & 1) != 0
			var x0: float = float(-hw + sx * sec_w) / 1024.0
			var y0: float = float(-hd + sy * sec_w) / 1024.0
			var x1: float = x0 + float(sec_w) / 1024.0
			var y1: float = y0 + float(sec_w) / 1024.0
			var p0: Vector2 = rig.world_to_screen(Vector3(x0, y0, 0.0))
			var p1: Vector2 = rig.world_to_screen(Vector3(x1, y0, 0.0))
			var p2: Vector2 = rig.world_to_screen(Vector3(x1, y1, 0.0))
			var p3: Vector2 = rig.world_to_screen(Vector3(x0, y1, 0.0))
			if not (_on_screen(p0, vp_sz) or _on_screen(p2, vp_sz)):
				continue
			var col: Color = Color(1.0, 0.65, 0.12, 0.65) if is_dirty else Color(0.18, 0.78, 0.92, 0.25)
			draw_polyline(PackedVector2Array([p0, p1, p2, p3, p0]), col, 1.0)

	# Draw cached sector flow directions (stride 2 inside cached sectors)
	var scache: Dictionary = flow.get("_sector_cache")
	for k in scache.keys():
		var entry: Dictionary = scache[k]
		var fx_arr: PackedInt32Array = entry.get("fx", PackedInt32Array())
		var fy_arr: PackedInt32Array = entry.get("fy", PackedInt32Array())
		if fx_arr.size() != 256 or fy_arr.size() != 256:
			continue
		var parts: PackedStringArray = str(k).split("|")
		if parts.is_empty():
			continue
		var sid: int = int(parts[0])
		var sx: int = sid & 7
		var sy: int = (sid >> 3) & 7
		for ly in range(1, 16, 4):
			for lx in range(1, 16, 4):
				var li: int = ly * 16 + lx
				var vx: int = int(fx_arr[li])
				var vy: int = int(fy_arr[li])
				if vx == 0 and vy == 0:
					continue
				var gx: int = sx * 16 + lx
				var gy: int = sy * 16 + ly
				var idx: int = gy * cw + gx
				if idx < 0 or idx >= cell_h.size():
					continue
				var w0: Vector3 = _cell_to_world_vs(flow, gx, gy, int(cell_h[idx]))
				var s0: Vector2 = rig.world_to_screen(w0)
				if not _on_screen(s0, vp_sz):
					continue
				var w1: Vector3 = w0 + Vector3(float(vx), float(vy), 0.0).normalized() * 5.0
				var s1: Vector2 = rig.world_to_screen(w1)
				draw_line(s0, s1, Color(0.24, 0.95, 0.85, 0.85), 1.5)


func _draw_fow_layer(flow: RefCounted, cw: int, cd: int, cell_h: PackedInt32Array, vp_sz: Vector2) -> void:
	var vis_arr: Array = flow.get("vis_mask")
	var exp_arr: Array = flow.get("explored_mask")
	if vis_arr.is_empty() or exp_arr.is_empty():
		return
	var vm: PackedByteArray = vis_arr[0]
	var em: PackedByteArray = exp_arr[0]
	for gy in range(0, cd, 3):
		var ro: int = gy * cw
		for gx in range(0, cw, 3):
			var idx: int = ro + gx
			var v: bool = idx < vm.size() and vm[idx] != 0
			var e: bool = idx < em.size() and em[idx] != 0
			if not v and not e:
				continue
			var s: Vector2 = rig.world_to_screen(_cell_to_world_vs(flow, gx, gy, int(cell_h[idx])))
			if not _on_screen(s, vp_sz):
				continue
			var col: Color = Color(0.25, 0.95, 0.42, 0.72) if v else Color(0.35, 0.56, 0.95, 0.42)
			draw_circle(s, 2.5 if v else 1.8, col)


func _draw_cbo_layer(flow: RefCounted, cw: int, _cd: int, cell_h: PackedInt32Array, vp_sz: Vector2) -> void:
	var bp: PackedInt32Array = flow.get("blast_pressure_q10")
	var bx: PackedInt32Array = flow.get("blast_dir_x_i8")
	var by: PackedInt32Array = flow.get("blast_dir_y_i8")
	var conf: PackedByteArray = flow.get("confine_u8")
	var touched: PackedInt32Array = flow.get("touched_blast_nodes")
	for node_i in touched:
		if node_i < 0 or node_i >= bp.size() or bp[node_i] <= 0:
			continue
		var cidx: int = node_i
		var z_q10: int = int(cell_h[cidx]) if cidx < cell_h.size() else 0
		if node_i >= cw * _cd:
			var b_lut: int = node_i - cw * _cd
			var f2c: PackedInt32Array = flow.get("bridge_flat_to_cell")
			var bdz: PackedInt32Array = flow.get("bridge_deck_z_q10")
			cidx = int(f2c[b_lut]) if b_lut < f2c.size() else 0
			z_q10 = int(bdz[b_lut]) if b_lut < bdz.size() else 24576
		var gx: int = cidx % cw
		var gy: int = cidx / cw
		var w0: Vector3 = _cell_to_world_vs(flow, gx, gy, z_q10)
		var s0: Vector2 = rig.world_to_screen(w0)
		if not _on_screen(s0, vp_sz):
			continue
		var p_norm: float = clampf(float(bp[node_i]) / 4096.0, 0.1, 1.0)
		draw_circle(s0, 3.0 + p_norm * 5.0, Color(1.0, 0.42, 0.14, 0.78))
		var dx: float = float(bx[node_i]) if node_i < bx.size() else 0.0
		var dy: float = float(by[node_i]) if node_i < by.size() else 0.0
		if absf(dx) + absf(dy) > 0.1:
			var s1: Vector2 = rig.world_to_screen(w0 + Vector3(dx, dy, 0.0).normalized() * 6.0)
			draw_line(s0, s1, Color(1.0, 0.90, 0.28, 0.92), 1.5)

	# Show high confinement cells on coarse stride
	for gy in range(0, _cd, 3):
		var ro: int = gy * cw
		for gx in range(0, cw, 3):
			var idx: int = ro + gx
			if idx < conf.size() and int(conf[idx]) >= 64:
				var s: Vector2 = rig.world_to_screen(_cell_to_world_vs(flow, gx, gy, int(cell_h[idx])))
				if _on_screen(s, vp_sz):
					draw_rect(Rect2(s - Vector2(2.0, 2.0), Vector2(4.0, 4.0)), Color(0.95, 0.30, 0.85, 0.55), false, 1.0)


func _draw_vsc_layer(flow: RefCounted, cw: int, cd: int, cell_h: PackedInt32Array, vp_sz: Vector2) -> void:
	var sm: PackedByteArray = flow.get("shadow_mask_u8")
	for gy in range(0, cd, 3):
		var ro: int = gy * cw
		for gx in range(0, cw, 3):
			var idx: int = ro + gx
			if idx >= sm.size():
				continue
			var m: int = int(sm[idx])
			if m == 0:
				continue
			var s: Vector2 = rig.world_to_screen(_cell_to_world_vs(flow, gx, gy, int(cell_h[idx])))
			if not _on_screen(s, vp_sz):
				continue
			if (m & 0x08) != 0:
				draw_circle(s, 3.0, Color(1.0, 0.92, 0.24, 0.85)) # sunbeam breach
			elif (m & 0x04) != 0:
				draw_circle(s, 2.8, Color(0.28, 0.86, 0.98, 0.78)) # bridge overhead canopy
			elif (m & 0x01) != 0:
				draw_circle(s, 2.2, Color(0.45, 0.32, 0.78, 0.65)) # shadow concealment


func _draw_acl_layer(flow: RefCounted, cw: int, cd: int, cell_h: PackedInt32Array, vp_sz: Vector2, font: Font) -> void:
	var pier: PackedByteArray = flow.get("pier_blocked_u8")
	for gy in range(0, cd, 2):
		var ro: int = gy * cw
		for gx in range(0, cw, 2):
			var idx: int = ro + gx
			if idx < pier.size() and pier[idx] != 0:
				var s: Vector2 = rig.world_to_screen(_cell_to_world_vs(flow, gx, gy, int(cell_h[idx])))
				if _on_screen(s, vp_sz):
					draw_rect(Rect2(s - Vector2(3.0, 3.0), Vector2(6.0, 6.0)), Color(0.98, 0.22, 0.22, 0.82), true)

	# Bridge span_dir status
	var plats: Array = flow.get("platforms_q10")
	var span_dirs: PackedInt32Array = sim.get("_span_dir") if sim.get("_span_dir") is PackedInt32Array else PackedInt32Array()
	for si in range(plats.size()):
		var sp: Dictionary = plats[si]
		var px: float = float(int(sp.get("pos_x_q10", 0))) / 1024.0
		var py: float = float(int(sp.get("pos_y_q10", 0))) / 1024.0
		var pz: float = float(int(sp.get("deck_z_q10", 24576))) / 1024.0
		var s: Vector2 = rig.world_to_screen(Vector3(px, py, pz))
		if _on_screen(s, vp_sz):
			var sd: int = int(span_dirs[si]) if si < span_dirs.size() else 0
			draw_circle(s, 5.0, Color(0.95, 0.82, 0.22, 0.9))
			if font != null:
				draw_string(font, s + Vector2(8.0, 4.0), "span#%d dir=%d" % [si, sd], HORIZONTAL_ALIGNMENT_LEFT, -1, 12, Color(1.0, 0.92, 0.4))

	# Unit Q10-ACL velocity vectors
	var units: Array = sim.get("units")
	for u_raw in units:
		if not (u_raw is Dictionary):
			continue
		var u: Dictionary = u_raw
		if not bool(u.get("alive", false)):
			continue
		var vx: int = int(u.get("vx_q10", 0))
		var vy: int = int(u.get("vy_q10", 0))
		if vx == 0 and vy == 0:
			continue
		var p3 := Vector3(float(int(u["x_q10"])) / 1024.0, float(int(u["y_q10"])) / 1024.0, float(int(u["z_q10"])) / 1024.0)
		var s0: Vector2 = rig.world_to_screen(p3)
		var s1: Vector2 = rig.world_to_screen(p3 + Vector3(float(vx), float(vy), 0.0).normalized() * 14.0)
		draw_line(s0, s1, Color(0.28, 0.96, 0.48, 0.92), 2.0)


func _draw_metrics_panel(_flow: RefCounted, vp_sz: Vector2, font: Font) -> void:
	var nf: int = maxi(2, int(sim.get("num_factions")))
	var panel_w: float = 290.0 if nf <= 2 else 340.0
	var panel_h: float = 132.0
	var rect := Rect2(vp_sz.x - panel_w - 14.0, 12.0, panel_w, panel_h)
	draw_rect(rect, Color(0.05, 0.07, 0.11, 0.84), true)
	draw_rect(rect, Color(0.32, 0.72, 0.96, 0.75), false, 1.0)
	if font == null:
		return

	var tick_i: int = int(sim.get("sim_tick"))
	var hash_i: int = int(sim.call("compute_sim_lockstep_hash")) if sim.has_method("compute_sim_lockstep_hash") else 0
	var cred_raw = sim.get("credits_i64")
	var cred_parts := PackedStringArray()
	var phase_parts := PackedStringArray()
	var alive_counts := PackedInt32Array()
	alive_counts.resize(nf)
	alive_counts.fill(0)
	for fi in range(nf):
		var ci: int = int(cred_raw[fi]) if (cred_raw is PackedInt64Array or cred_raw is Array) and fi < cred_raw.size() else 0
		cred_parts.append("P%d=%d" % [fi, ci])
		var phi: int = int(ai_phases[fi]) if fi < ai_phases.size() else 0
		phase_parts.append(str(phi))

	for u_raw in sim.get("units"):
		if u_raw is Dictionary and bool(u_raw.get("alive", false)):
			var uf: int = int(u_raw.get("faction", 0))
			if uf >= 0 and uf < nf:
				alive_counts[uf] += 1
	var unit_parts := PackedStringArray()
	for fi in range(nf):
		unit_parts.append("P%d=%d" % [fi, alive_counts[fi]])

	var aud_ok: bool = audio_bus != null and is_instance_valid(audio_bus)
	var aud_played: int = int(audio_bus.get("played_count")) if aud_ok else 0
	var aud_muted: int = int(audio_bus.get("fow_muted_count")) if aud_ok else 0

	var lines := [
		"DEBUG [F1-F6] | Tick: %d" % tick_i,
		"Hash: 0x%X" % hash_i,
		"Credits: %s" % " | ".join(cred_parts),
		"Autopilot (F8): %s | AI=[%s]" % ["ON" if autopilot_enabled else "OFF", ", ".join(phase_parts)],
		"Units: %s" % " | ".join(unit_parts),
		"Audio: played=%d | fow_muted=%d" % [aud_played, aud_muted],
	]
	for li in range(lines.size()):
		draw_string(font, Vector2(rect.position.x + 10.0, rect.position.y + 20.0 + float(li) * 19.0), lines[li], HORIZONTAL_ALIGNMENT_LEFT, -1, 13, Color(0.88, 0.94, 1.0))
