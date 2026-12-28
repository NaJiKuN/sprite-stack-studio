@tool
class_name RtsAudioBus
extends Node2D

## VoxelStack Studio v1.5.3 — Procedural Synth Multi-Layer Audio Bus (`RtsAudioBus.gd`)
##
## - Pure in-memory 16-bit mono PCM (`AudioStreamWAV`, 22050 Hz, `stereo = false`) — 0 `.wav` files in Git.
## - Deterministic integer PRNG + FM Operator + 1-Pole LP/BP Filtered Noise + Exponential Pitch/Amp Envelopes.
## - 6 distinct sound signatures (`fire`, `laser`, `blast`, `hit`, `build`, `ui`) + `register_stream()` override API.
## - Fixed pool of 16 `AudioStreamPlayer2D` nodes (`attenuation = 0.0`, `max_distance = 100000.0`) + internal
##   `AudioListener2D` synced to viewport center in `drain_and_play()` (independent of `Camera2D`).
## - Strict FOW mute for unseen enemy events, quadratic distance attenuation (`R_max = 420.0`), and
##   unified screen/camera-yaw stereo panning.

const MIX_RATE := 22050
const POOL_SIZE := 16
const R_MAX := 420.0

const COOLDOWN_MS := {
	"fire": 45,
	"laser": 45,
	"blast": 80,
	"hit": 60,
	"build": 120,
	"ui": 40,
	"artillery": 90,
	"missile": 55,
	"ability": 120,
}

const BASE_GAINS := {
	"fire": 0.72,
	"laser": 0.68,
	"blast": 0.95,
	"hit": 0.78,
	"build": 0.65,
	"ui": 0.55,
	"artillery": 0.88,
	"missile": 0.72,
	"ability": 0.76,
}

var _streams: Dictionary = {}
var _pool: Array[AudioStreamPlayer2D] = []
var _pool_cursor: int = 0
var _listener: AudioListener2D = null
var _last_play_ms: Dictionary = {}
var _rng_state: int = 0x5EED15329A4B7C13

# Telemetry / verification state
var last_pan: float = 0.0
var last_volume_db: float = -80.0
var last_kind: String = ""
var played_count: int = 0
var fow_muted_count: int = 0


func _init() -> void:
	_ensure_initialized()


func _enter_tree() -> void:
	_ensure_initialized()
	if _listener != null and is_instance_valid(_listener):
		_listener.make_current()


func _ready() -> void:
	_ensure_initialized()
	if _listener != null and is_instance_valid(_listener):
		_listener.make_current()


func _ensure_initialized() -> void:
	if _listener == null:
		_listener = AudioListener2D.new()
		_listener.name = "RtsAudioListener2D"
		add_child(_listener)
	if _pool.is_empty():
		for i in range(POOL_SIZE):
			var p := AudioStreamPlayer2D.new()
			p.name = "AudioVoice_%d" % i
			p.attenuation = 0.0
			p.max_distance = 100000.0
			p.panning_strength = 1.0
			add_child(p)
			_pool.append(p)
	if _streams.is_empty():
		_synth_default_bank()


func _next_rand_signed() -> float:
	# Deterministic xorshift64* integer PRNG -> [-1.0, +1.0]
	var x: int = _rng_state
	x ^= (x >> 12) & 0xFFFFFFFFFFFFF
	x ^= (x << 25) & 0x7FFFFFFFFFFFFFFF
	x ^= (x >> 27) & 0x1FFFFFFFFFFFFF
	if x == 0:
		x = 0x1E3779B97F4A7C15
	_rng_state = x
	var u24: int = (x >> 16) & 0xFFFFFF
	return (float(u24) / 8388607.5) - 1.0


func _synth_default_bank() -> void:
	_rng_state = 0x13579BDF2468ACE1
	_streams["fire"] = _synthesize_signature("fire")
	_streams["laser"] = _synthesize_signature("laser")
	_streams["blast"] = _synthesize_signature("blast")
	_streams["hit"] = _synthesize_signature("hit")
	_streams["build"] = _synthesize_signature("build")
	_streams["ui"] = _synthesize_signature("ui")
	_streams["artillery"] = _synthesize_signature("artillery")
	_streams["missile"] = _synthesize_signature("missile")
	_streams["ability"] = _synthesize_signature("ability")


func _synthesize_signature(kind: String) -> AudioStreamWAV:
	var duration_sec: float = 0.18
	match kind:
		"fire":
			duration_sec = 0.18
		"laser":
			duration_sec = 0.22
		"blast":
			duration_sec = 0.48
		"hit":
			duration_sec = 0.14
		"build":
			duration_sec = 0.26
		"ui":
			duration_sec = 0.07
		"artillery":
			duration_sec = 0.36
		"missile":
			duration_sec = 0.28
		"ability":
			duration_sec = 0.34

	var n_samples: int = maxi(64, int(round(duration_sec * float(MIX_RATE))))
	var pcm := PackedByteArray()
	pcm.resize(n_samples * 2)

	var car_phase: float = 0.0
	var mod_phase: float = 0.0
	var lp_state: float = 0.0
	var lp_prev: float = 0.0
	var inv_sr: float = 1.0 / float(MIX_RATE)

	for i in range(n_samples):
		var t: float = float(i) * inv_sr
		var u: float = float(i) / float(maxi(1, n_samples - 1))
		var atk: float = clampf(t / 0.004, 0.0, 1.0)
		var noise: float = _next_rand_signed()
		var sample_f: float = 0.0

		if kind == "fire":
			# Punchy cannon/MG: downward FM chirp + sharp BP noise transient
			var f_car: float = 55.0 + 185.0 * exp(-t * 36.0)
			var f_mod: float = f_car * 1.5
			var mod_idx: float = 3.2 * exp(-t * 28.0)
			mod_phase += TAU * f_mod * inv_sr
			car_phase += TAU * f_car * inv_sr
			var fm: float = sin(car_phase + mod_idx * sin(mod_phase))
			lp_state += 0.35 * (noise - lp_state)
			var bp_noise: float = lp_state - lp_prev
			lp_prev = lp_state * 0.65
			var env: float = atk * exp(-t * 21.0)
			sample_f = (0.58 * fm + 0.72 * bp_noise) * env

		elif kind == "laser":
			# Descending resonant FM beam sweep
			var f_car: float = 200.0 + 760.0 * exp(-t * 11.5)
			var f_mod: float = f_car * 0.5
			var mod_idx: float = 1.85 * exp(-t * 6.0)
			mod_phase += TAU * f_mod * inv_sr
			car_phase += TAU * f_car * inv_sr
			var fm: float = sin(car_phase + mod_idx * sin(mod_phase))
			lp_state += 0.18 * (noise - lp_state)
			var env: float = atk * exp(-t * 10.5) * (1.0 - u * u * 0.35)
			sample_f = (0.82 * fm + 0.14 * lp_state) * env

		elif kind == "blast":
			# Deep sub-bass thump + heavy 1-pole LP explosion rumble
			var f_car: float = 28.0 + 92.0 * exp(-t * 14.0)
			var f_mod: float = 47.0
			var mod_idx: float = 2.6 * exp(-t * 9.0)
			mod_phase += TAU * f_mod * inv_sr
			car_phase += TAU * f_car * inv_sr
			var fm: float = sin(car_phase + mod_idx * sin(mod_phase))
			lp_state += 0.08 * (noise - lp_state)
			var env_sub: float = atk * exp(-t * 6.5)
			var env_rumble: float = clampf(t / 0.012, 0.0, 1.0) * exp(-t * 4.8)
			sample_f = 0.55 * fm * env_sub + 0.85 * lp_state * env_rumble

		elif kind == "hit":
			# Metallic armor impact clang + crisp high-frequency snap
			var f_car: float = 380.0 + 180.0 * exp(-t * 32.0)
			var f_mod: float = 617.0
			var mod_idx: float = 2.9 * exp(-t * 24.0)
			mod_phase += TAU * f_mod * inv_sr
			car_phase += TAU * f_car * inv_sr
			var fm: float = sin(car_phase + mod_idx * sin(mod_phase))
			lp_state += 0.48 * (noise - lp_state)
			var hp_noise: float = noise - lp_state
			var env: float = atk * exp(-t * 25.0)
			sample_f = (0.64 * fm + 0.48 * hp_noise) * env

		elif kind == "build":
			# Two ascending harmonic FM chimes
			var second_step: bool = t >= 0.115
			var t_seg: float = (t - 0.115) if second_step else t
			var f_car: float = 520.0 if second_step else 346.67
			var f_mod: float = f_car * 2.0
			var mod_idx: float = 1.15 * exp(-t_seg * 14.0)
			mod_phase += TAU * f_mod * inv_sr
			car_phase += TAU * f_car * inv_sr
			var fm: float = sin(car_phase + mod_idx * sin(mod_phase))
			var env: float = clampf(t_seg / 0.005, 0.0, 1.0) * exp(-t_seg * 12.0)
			sample_f = 0.72 * fm * env

		elif kind == "artillery":
			# Heavy cannon boom + short low-mid breech thump
			var f_car: float = 36.0 + 135.0 * exp(-t * 16.0)
			var f_mod: float = f_car * 1.4
			var mod_idx: float = 2.8 * exp(-t * 12.0)
			mod_phase += TAU * f_mod * inv_sr
			car_phase += TAU * f_car * inv_sr
			var fm: float = sin(car_phase + mod_idx * sin(mod_phase))
			lp_state += 0.16 * (noise - lp_state)
			var env_b: float = atk * exp(-t * 7.5)
			sample_f = (0.64 * fm + 0.62 * lp_state) * env_b

		elif kind == "missile":
			# Pressurized whoosh + rising ignition whine
			var f_car: float = 320.0 + 480.0 * u
			var f_mod: float = f_car * 0.5
			var mod_idx: float = 1.3 * (1.0 - 0.5 * u)
			mod_phase += TAU * f_mod * inv_sr
			car_phase += TAU * f_car * inv_sr
			var fm: float = sin(car_phase + mod_idx * sin(mod_phase))
			lp_state += 0.30 * (noise - lp_state)
			var bp_noise: float = lp_state - lp_prev
			lp_prev = lp_state * 0.60
			var env_m: float = clampf(t / 0.015, 0.0, 1.0) * exp(-t * 7.0)
			sample_f = (0.36 * fm + 0.78 * bp_noise) * env_m

		elif kind == "ability":
			# Harmonic pulse shimmer sweep
			var f_car: float = 240.0 + 620.0 * (1.0 - exp(-t * 8.0))
			var f_mod: float = f_car * 1.5
			var mod_idx: float = 2.1 * exp(-t * 5.0)
			mod_phase += TAU * f_mod * inv_sr
			car_phase += TAU * f_car * inv_sr
			var fm: float = sin(car_phase + mod_idx * sin(mod_phase))
			var env_a: float = clampf(t / 0.008, 0.0, 1.0) * exp(-t * 6.5)
			sample_f = 0.74 * fm * env_a

		else: # "ui"
			# Clean ascending FM confirmation click
			var f_car: float = 640.0 + 260.0 * u
			var f_mod: float = f_car * 0.5
			var mod_idx: float = 0.85 * (1.0 - u)
			mod_phase += TAU * f_mod * inv_sr
			car_phase += TAU * f_car * inv_sr
			var fm: float = sin(car_phase + mod_idx * sin(mod_phase))
			var env: float = clampf(t / 0.003, 0.0, 1.0) * exp(-t * 42.0)
			sample_f = 0.68 * fm * env

		var s_i16: int = clampi(int(round(clampf(sample_f, -1.0, 1.0) * 30000.0)), -32767, 32767)
		pcm.encode_s16(i * 2, s_i16)

	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = MIX_RATE
	wav.stereo = false
	wav.data = pcm
	return wav


## Override or register a custom stream for any sound kind (`fire`, `laser`, `blast`, `hit`, `build`, `ui`).
func register_stream(kind: String, stream: AudioStream) -> void:
	if stream != null and not kind.is_empty():
		_streams[kind] = stream


func get_stream(kind: String) -> AudioStream:
	return _streams.get(kind, null)


func reset_cooldowns() -> void:
	_last_play_ms.clear()


func reset_telemetry() -> void:
	last_pan = 0.0
	last_volume_db = -80.0
	last_kind = ""
	played_count = 0
	fow_muted_count = 0
	_last_play_ms.clear()


func _acquire_player() -> AudioStreamPlayer2D:
	for i in range(POOL_SIZE):
		var idx: int = (_pool_cursor + i) % POOL_SIZE
		var p: AudioStreamPlayer2D = _pool[idx]
		if not p.playing:
			_pool_cursor = (idx + 1) % POOL_SIZE
			return p
	var fallback: AudioStreamPlayer2D = _pool[_pool_cursor]
	_pool_cursor = (_pool_cursor + 1) % POOL_SIZE
	return fallback


## Drain strictly `sim.drain_pending_audio_events()` (never VFX/Env/Carve queues!),
## apply strict FOW mute, quadratic distance attenuation around `cam_center_vs`, and unified stereo pan.
func drain_and_play(sim: RefCounted, cam_center_vs: Vector3, cam_yaw_rad: float, rig: Control = null) -> int:
	_ensure_initialized()
	var vis_sz: Vector2 = get_viewport().get_visible_rect().size if is_inside_tree() else Vector2(1280.0, 720.0)
	if vis_sz.x <= 1.0:
		vis_sz = Vector2(1280.0, 720.0)
	if _listener != null and is_instance_valid(_listener):
		_listener.global_position = vis_sz * 0.5

	if sim == null or not sim.has_method("drain_pending_audio_events"):
		return 0
	var events: Array = sim.drain_pending_audio_events()
	if events.is_empty():
		return 0

	var now_ms: int = Time.get_ticks_msec()
	var rig_cam_synced: bool = false
	if rig != null and is_instance_valid(rig):
		var p_center = rig.get("_present_cam_center_vs")
		if p_center is Vector3 and (p_center as Vector3).distance_to(cam_center_vs) <= 1.0:
			rig_cam_synced = true

	var played_now: int = 0
	var inv_q10: float = 1.0 / 1024.0
	for ev_raw in events:
		if not (ev_raw is Dictionary):
			continue
		var ev: Dictionary = ev_raw
		var kind: String = str(ev.get("kind", "ui"))
		var faction: int = int(ev.get("faction", 0))
		var x_q10: int = int(ev.get("x_q10", 0))
		var y_q10: int = int(ev.get("y_q10", 0))

		# Strict FOW mute: any enemy sound outside friendly vision is muted immediately.
		if faction != 0 and sim.has_method("is_world_visible_q10"):
			if not bool(sim.is_world_visible_q10(0, x_q10, y_q10)):
				fow_muted_count += 1
				continue

		var ev_x: float = float(x_q10) * inv_q10
		var ev_y: float = float(y_q10) * inv_q10
		var dx: float = ev_x - cam_center_vs.x
		var dy: float = ev_y - cam_center_vs.y
		var d: float = sqrt(dx * dx + dy * dy)
		if d >= R_MAX:
			continue

		var cd_ms: int = int(COOLDOWN_MS.get(kind, 45))
		if _last_play_ms.has(kind) and (now_ms - int(_last_play_ms[kind])) < cd_ms:
			continue

		var stream: AudioStream = _streams.get(kind, _streams.get("ui", null))
		if stream == null:
			continue

		var base_gain: float = float(BASE_GAINS.get(kind, 0.70))
		var falloff: float = 1.0 - (d / R_MAX)
		var vol_db: float = linear_to_db(maxf(0.001, base_gain * falloff * falloff))

		var pan: float = 0.0
		if rig_cam_synced:
			var ev_pos_vs := Vector3(ev_x, ev_y, float(int(ev.get("z_q10", 0))) * inv_q10)
			var scr: Vector2 = rig.world_to_screen(ev_pos_vs)
			var half_scr_w: float = maxf(1.0, rig.get_display_size().x * 0.5)
			pan = clampf((scr.x - half_scr_w) / half_scr_w, -1.0, 1.0)
		else:
			var half_view_w: float = (rig.get_world_view_size().x * 0.5) if (rig != null and is_instance_valid(rig)) else 240.0
			pan = clampf((dx * cos(cam_yaw_rad) - dy * sin(cam_yaw_rad)) / maxf(1.0, half_view_w), -1.0, 1.0)

		var player: AudioStreamPlayer2D = _acquire_player()
		player.stream = stream
		player.volume_db = vol_db
		player.global_position = Vector2(vis_sz.x * 0.5 + pan * vis_sz.x * 0.5, vis_sz.y * 0.5)
		if player.is_inside_tree():
			player.play()

		_last_play_ms[kind] = now_ms
		last_pan = pan
		last_volume_db = vol_db
		last_kind = kind
		played_count += 1
		played_now += 1

	return played_now
