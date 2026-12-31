@tool
class_name SpriteStackVfx2D
extends RefCounted

## VoxelStack Studio v1.6.7 — Declarative Pixel-Art VFX Compiler & Executor (`vsvfx/1`)
##
## Clean-room architecture inspired by `OpenDCAI/GameFactory-3A` (Apache-2.0):
##   - declarative effect-tree schema with closed role/node vocabularies,
##   - 5-stage monotonic temporal envelope (`start_s -> appear_s -> climax_s -> sustain_s -> dissipate_s`),
##   - explicit `degraded` / `schema_notes` verification reporting alongside closed budgets.
## Zero code was copied. Zero asset paths. Pure GDScript + bit-exact 16-bit split `mulberry32` PRNG
## matching Python `engine/vfx_tree.py` and JS `runtime/sprite_stack_runtime.js` across all 32 bits.

const VFX_SCHEMA: String = "vsvfx/1"

const VFX_ROLES: PackedStringArray = [
	"muzzle_flash",
	"explosion",
	"hit_spark",
	"impact_dust",
	"beam_pulse",
	"signal_beacon",
	"aura_ring",
	"heal_shimmer",
	"smoke_plume",
	"water_splash",
	"debris_burst",
]

const VFX_NODE_KINDS: PackedStringArray = [
	"flash",
	"burst",
	"ring",
	"arc",
	"trail",
	"shockwave",
	"smoke",
	"debris",
	"light_pulse",
	"decal_scorch",
]

const VFX_Z_LAYERS: PackedStringArray = ["over", "ground"]

const GROUND_DEFAULT_KINDS: PackedStringArray = [
	"ring",
	"shockwave",
	"decal_scorch",
	"water_splash",
]

const ENVELOPE_KEYS: PackedStringArray = [
	"start_s",
	"appear_s",
	"climax_s",
	"sustain_s",
	"dissipate_s",
]

const MAX_NODES: int = 16
const MAX_SPECKS_PER_NODE: int = 48
const MAX_TOTAL_PEAK_SPECKS: int = 192
const MAX_DURATION_S: float = 10.0
const MAX_HIT_FLASH_S: float = 0.4
const MAX_HITSTOP_S: float = 0.15
const MAX_CAMERA_KICK_PX: float = 12.0
const MAX_CAMERA_KICK_S: float = 0.5
const MAX_RADIUS_PX: float = 128.0
const MAX_PIXEL_SIZE: int = 8
const MAX_OUTLINE_PX: int = 2
const MAX_RAMP_STOPS: int = 12

const DEFAULT_HIT_FLASH_HEX: String = "#fff7e6"
const DEFAULT_INK_OUTLINE: Color = Color(11.0 / 255.0, 15.0 / 255.0, 20.0 / 255.0, 1.0)

## Embedded 6 built-in studio palettes (144 hex stops verbatim from `engine/palette.py`)
const BUILTIN_PALETTES: Dictionary = {
	"steel_command": [
		"#0b0f14", "#151c24", "#222c38", "#324050", "#46586b", "#5d7287",
		"#7990a6", "#9bb1c4", "#c2d2e0", "#e6eef5", "#1b2128", "#2d353e",
		"#444e59", "#606b77", "#808b96", "#a4aeb8", "#2a312d", "#454f49",
		"#68746c", "#4b382a", "#75563f", "#a37856", "#3d5466", "#6c8aa1",
	],
	"desert_armor": [
		"#14100d", "#241b15", "#382a20", "#4f3b2c", "#694e38", "#856548",
		"#a37f5a", "#bf9b71", "#d9b88c", "#edd2ab", "#f7e5c8", "#332c22",
		"#4f4534", "#6e6149", "#8e7e60", "#afa07d", "#cdc09e", "#4d2318",
		"#733624", "#9c4e33", "#c26c48", "#363b40", "#5b6269", "#878f96",
	],
	"cyber_neon": [
		"#090a14", "#121526", "#1c223b", "#283254", "#364570", "#485c8f",
		"#5e76ad", "#7a95cc", "#9cb7e6", "#c7dbff", "#171429", "#282245",
		"#3d3466", "#564a8a", "#7264ad", "#9183cf", "#1a2936", "#294052",
		"#3c5c73", "#547c96", "#719fb8", "#94c4db", "#3a253d", "#5e3c63",
	],
	"olive_ops": [
		"#0d110c", "#1a2117", "#293323", "#3b4731", "#4f5e40", "#657851",
		"#7e9465", "#9bb07d", "#bacca0", "#dae6c3", "#26241c", "#3d392c",
		"#57513f", "#736c54", "#91896d", "#b0a78b", "#24292b", "#394042",
		"#535c5e", "#717b7d", "#939ea1", "#4a3525", "#6e4f36", "#966d4b",
	],
	"endesga32": [
		"#be4a2f", "#d77643", "#ead4aa", "#e4a672", "#b86f50", "#733e39",
		"#3e2731", "#a22633", "#e43b44", "#f77622", "#feae34", "#fee761",
		"#63c74d", "#3e8948", "#265c42", "#193c3e", "#124e89", "#0099db",
		"#2ce8f5", "#ffffff", "#c0cbdc", "#8b9bb4", "#5a6988", "#3a4466",
		"#262b44", "#181425", "#ff0044", "#68386c", "#b55088", "#f6757a",
		"#e8b796", "#c28569",
	],
	"pico8": [
		"#000000", "#1d2b53", "#7e2553", "#008751",
		"#ab5236", "#5f574f", "#c2c3c7", "#fff1e8",
		"#ff004d", "#ffa300", "#ffec27", "#00e436",
		"#29adff", "#83769c", "#ff77a8", "#ffccaa",
	],
}

## 6 canonical built-in `vsvfx/1` presets matching `engine/vfx_tree.py`
const _BUILTIN_PRESETS: Dictionary = {
	"cannon_muzzle": {
		"schema": "vsvfx/1",
		"id": "cannon_muzzle",
		"role": "muzzle_flash",
		"palette_id": "endesga32",
		"seed": 1001,
		"game_feel": {
			"hit_flash_s": 0.0,
			"hit_flash_color": "#ffffff",
			"hitstop_s": 0.0,
			"camera_kick_px": 2.5,
			"camera_kick_s": 0.10,
		},
		"nodes": [
			{
				"id": "core_flash",
				"kind": "flash",
				"z_layer": "over",
				"count": 1,
				"radius_px": 9.0,
				"pixel_size": 2,
				"outline_px": 1,
				"ramp": ["#ffffff", "#fee761", "#f77622"],
				"envelope": {"start_s": 0.0, "appear_s": 0.0, "climax_s": 0.04, "sustain_s": 0.08, "dissipate_s": 0.14},
			},
			{
				"id": "muzzle_light",
				"kind": "light_pulse",
				"z_layer": "over",
				"count": 0,
				"radius_px": 28.0,
				"pixel_size": 1,
				"outline_px": 0,
				"ramp": ["#fee761", "#f77622"],
				"envelope": {"start_s": 0.0, "appear_s": 0.0, "climax_s": 0.05, "sustain_s": 0.09, "dissipate_s": 0.18},
			},
			{
				"id": "sparks",
				"kind": "burst",
				"z_layer": "over",
				"count": 12,
				"radius_px": 18.0,
				"pixel_size": 1,
				"outline_px": 1,
				"spread_deg": 55.0,
				"speed_px_s": 90.0,
				"gravity_px_s2": 30.0,
				"ramp": ["#ffffff", "#fee761", "#f77622", "#be4a2f"],
				"envelope": {"start_s": 0.0, "appear_s": 0.02, "climax_s": 0.06, "sustain_s": 0.14, "dissipate_s": 0.24},
			},
			{
				"id": "muzzle_smoke",
				"kind": "smoke",
				"z_layer": "over",
				"count": 8,
				"radius_px": 14.0,
				"pixel_size": 2,
				"outline_px": 1,
				"rise_px_s": 24.0,
				"ramp": ["#ead4aa", "#c0cbdc", "#8b9bb4", "#5a6988"],
				"envelope": {"start_s": 0.03, "appear_s": 0.08, "climax_s": 0.16, "sustain_s": 0.30, "dissipate_s": 0.52},
			},
		],
	},
	"artillery_explosion": {
		"schema": "vsvfx/1",
		"id": "artillery_explosion",
		"role": "explosion",
		"palette_id": "endesga32",
		"seed": 2002,
		"game_feel": {
			"hit_flash_s": 0.0,
			"hit_flash_color": "#fee761",
			"hitstop_s": 0.0,
			"camera_kick_px": 7.0,
			"camera_kick_s": 0.28,
		},
		"nodes": [
			{
				"id": "ground_shockwave",
				"kind": "shockwave",
				"z_layer": "ground",
				"count": 1,
				"radius_px": 24.0,
				"pixel_size": 1,
				"outline_px": 1,
				"ramp": ["#fee761", "#ead4aa", "#8b9bb4"],
				"envelope": {"start_s": 0.0, "appear_s": 0.02, "climax_s": 0.09, "sustain_s": 0.18, "dissipate_s": 0.36},
			},
			{
				"id": "blast_light",
				"kind": "light_pulse",
				"z_layer": "over",
				"count": 0,
				"radius_px": 46.0,
				"pixel_size": 1,
				"outline_px": 0,
				"ramp": ["#ffffff", "#fee761", "#f77622"],
				"envelope": {"start_s": 0.0, "appear_s": 0.0, "climax_s": 0.08, "sustain_s": 0.18, "dissipate_s": 0.38},
			},
			{
				"id": "scorch_mark",
				"kind": "decal_scorch",
				"z_layer": "ground",
				"count": 0,
				"radius_px": 14.0,
				"pixel_size": 1,
				"outline_px": 0,
				"ramp": ["#181425", "#262b44", "#3e2731"],
				"envelope": {"start_s": 0.0, "appear_s": 0.02, "climax_s": 0.12, "sustain_s": 1.20, "dissipate_s": 1.60},
			},
			{
				"id": "core_flash",
				"kind": "flash",
				"z_layer": "over",
				"count": 1,
				"radius_px": 13.0,
				"pixel_size": 2,
				"outline_px": 1,
				"ramp": ["#ffffff", "#fee761", "#f77622"],
				"envelope": {"start_s": 0.0, "appear_s": 0.0, "climax_s": 0.06, "sustain_s": 0.14, "dissipate_s": 0.24},
			},
			{
				"id": "blast_ring",
				"kind": "ring",
				"z_layer": "ground",
				"count": 1,
				"radius_px": 20.0,
				"pixel_size": 1,
				"outline_px": 1,
				"ramp": ["#f77622", "#be4a2f", "#3e2731"],
				"envelope": {"start_s": 0.02, "appear_s": 0.06, "climax_s": 0.14, "sustain_s": 0.24, "dissipate_s": 0.44},
			},
			{
				"id": "ember_burst",
				"kind": "burst",
				"z_layer": "over",
				"count": 20,
				"radius_px": 22.0,
				"pixel_size": 1,
				"outline_px": 1,
				"speed_px_s": 88.0,
				"gravity_px_s2": 75.0,
				"ramp": ["#ffffff", "#fee761", "#f77622", "#e43b44", "#733e39"],
				"envelope": {"start_s": 0.0, "appear_s": 0.04, "climax_s": 0.14, "sustain_s": 0.30, "dissipate_s": 0.56},
			},
			{
				"id": "shrapnel",
				"kind": "debris",
				"z_layer": "over",
				"count": 10,
				"radius_px": 22.0,
				"pixel_size": 2,
				"outline_px": 1,
				"speed_px_s": 72.0,
				"gravity_px_s2": 140.0,
				"ramp": ["#733e39", "#3e2731", "#262b44", "#181425"],
				"envelope": {"start_s": 0.02, "appear_s": 0.06, "climax_s": 0.20, "sustain_s": 0.46, "dissipate_s": 0.78},
			},
			{
				"id": "smoke_column",
				"kind": "smoke",
				"z_layer": "over",
				"count": 16,
				"radius_px": 18.0,
				"pixel_size": 3,
				"outline_px": 1,
				"rise_px_s": 32.0,
				"ramp": ["#feae34", "#b86f50", "#5a6988", "#3a4466", "#262b44"],
				"envelope": {"start_s": 0.06, "appear_s": 0.16, "climax_s": 0.32, "sustain_s": 0.65, "dissipate_s": 1.10},
			},
		],
	},
	"armor_hit_spark": {
		"schema": "vsvfx/1",
		"id": "armor_hit_spark",
		"role": "hit_spark",
		"palette_id": "endesga32",
		"seed": 3003,
		"game_feel": {
			"hit_flash_s": 0.08,
			"hit_flash_color": "#ffffff",
			"hitstop_s": 0.045,
			"camera_kick_px": 2.0,
			"camera_kick_s": 0.08,
		},
		"nodes": [
			{
				"id": "impact_flash",
				"kind": "flash",
				"z_layer": "over",
				"count": 1,
				"radius_px": 7.0,
				"pixel_size": 1,
				"outline_px": 1,
				"ramp": ["#ffffff", "#fee761", "#f77622"],
				"envelope": {"start_s": 0.0, "appear_s": 0.0, "climax_s": 0.03, "sustain_s": 0.06, "dissipate_s": 0.12},
			},
			{
				"id": "ricochet_sparks",
				"kind": "burst",
				"z_layer": "over",
				"count": 14,
				"radius_px": 16.0,
				"pixel_size": 1,
				"outline_px": 1,
				"speed_px_s": 96.0,
				"gravity_px_s2": 95.0,
				"ramp": ["#ffffff", "#fee761", "#f77622", "#be4a2f"],
				"envelope": {"start_s": 0.0, "appear_s": 0.02, "climax_s": 0.07, "sustain_s": 0.14, "dissipate_s": 0.26},
			},
			{
				"id": "spark_light",
				"kind": "light_pulse",
				"z_layer": "over",
				"count": 0,
				"radius_px": 20.0,
				"pixel_size": 1,
				"outline_px": 0,
				"ramp": ["#fee761", "#f77622"],
				"envelope": {"start_s": 0.0, "appear_s": 0.0, "climax_s": 0.04, "sustain_s": 0.07, "dissipate_s": 0.14},
			},
		],
	},
	"emp_pulse": {
		"schema": "vsvfx/1",
		"id": "emp_pulse",
		"role": "aura_ring",
		"palette_id": "cyber_neon",
		"seed": 4004,
		"game_feel": {
			"hit_flash_s": 0.06,
			"hit_flash_color": "#c7dbff",
			"hitstop_s": 0.0,
			"camera_kick_px": 3.0,
			"camera_kick_s": 0.14,
		},
		"nodes": [
			{
				"id": "emp_ring",
				"kind": "ring",
				"z_layer": "ground",
				"count": 1,
				"radius_px": 24.0,
				"pixel_size": 1,
				"outline_px": 1,
				"ramp": ["#c7dbff", "#94c4db", "#719fb8", "#547c96"],
				"envelope": {"start_s": 0.0, "appear_s": 0.03, "climax_s": 0.12, "sustain_s": 0.26, "dissipate_s": 0.48},
			},
			{
				"id": "electric_arcs",
				"kind": "arc",
				"z_layer": "over",
				"count": 8,
				"radius_px": 18.0,
				"pixel_size": 1,
				"outline_px": 1,
				"ramp": ["#c7dbff", "#9cb7e6", "#9183cf", "#7264ad"],
				"envelope": {"start_s": 0.0, "appear_s": 0.02, "climax_s": 0.10, "sustain_s": 0.24, "dissipate_s": 0.42},
			},
			{
				"id": "emp_light",
				"kind": "light_pulse",
				"z_layer": "over",
				"count": 0,
				"radius_px": 38.0,
				"pixel_size": 1,
				"outline_px": 0,
				"ramp": ["#c7dbff", "#7a95cc"],
				"envelope": {"start_s": 0.0, "appear_s": 0.0, "climax_s": 0.10, "sustain_s": 0.22, "dissipate_s": 0.44},
			},
			{
				"id": "static_specks",
				"kind": "burst",
				"z_layer": "over",
				"count": 12,
				"radius_px": 20.0,
				"pixel_size": 1,
				"outline_px": 1,
				"speed_px_s": 56.0,
				"gravity_px_s2": -10.0,
				"ramp": ["#c7dbff", "#94c4db", "#7a95cc"],
				"envelope": {"start_s": 0.02, "appear_s": 0.06, "climax_s": 0.14, "sustain_s": 0.28, "dissipate_s": 0.46},
			},
		],
	},
	"water_impact": {
		"schema": "vsvfx/1",
		"id": "water_impact",
		"role": "water_splash",
		"palette_id": "endesga32",
		"seed": 5005,
		"game_feel": {
			"hit_flash_s": 0.0,
			"hit_flash_color": "#c0cbdc",
			"hitstop_s": 0.0,
			"camera_kick_px": 2.0,
			"camera_kick_s": 0.10,
		},
		"nodes": [
			{
				"id": "splash_ring",
				"kind": "ring",
				"z_layer": "ground",
				"count": 1,
				"radius_px": 18.0,
				"pixel_size": 1,
				"outline_px": 1,
				"ramp": ["#ffffff", "#c0cbdc", "#2ce8f5", "#0099db"],
				"envelope": {"start_s": 0.0, "appear_s": 0.03, "climax_s": 0.12, "sustain_s": 0.26, "dissipate_s": 0.50},
			},
			{
				"id": "ripple_wave",
				"kind": "shockwave",
				"z_layer": "ground",
				"count": 1,
				"radius_px": 24.0,
				"pixel_size": 1,
				"outline_px": 0,
				"ramp": ["#c0cbdc", "#2ce8f5", "#124e89"],
				"envelope": {"start_s": 0.04, "appear_s": 0.10, "climax_s": 0.22, "sustain_s": 0.40, "dissipate_s": 0.68},
			},
			{
				"id": "droplets",
				"kind": "burst",
				"z_layer": "over",
				"count": 18,
				"radius_px": 18.0,
				"pixel_size": 1,
				"outline_px": 1,
				"speed_px_s": 76.0,
				"gravity_px_s2": 150.0,
				"ramp": ["#ffffff", "#c0cbdc", "#2ce8f5", "#0099db"],
				"envelope": {"start_s": 0.0, "appear_s": 0.04, "climax_s": 0.14, "sustain_s": 0.30, "dissipate_s": 0.54},
			},
			{
				"id": "spray_mist",
				"kind": "smoke",
				"z_layer": "over",
				"count": 8,
				"radius_px": 14.0,
				"pixel_size": 2,
				"outline_px": 0,
				"rise_px_s": 18.0,
				"ramp": ["#ffffff", "#c0cbdc", "#8b9bb4"],
				"envelope": {"start_s": 0.04, "appear_s": 0.12, "climax_s": 0.24, "sustain_s": 0.42, "dissipate_s": 0.68},
			},
		],
	},
	"building_collapse_dust": {
		"schema": "vsvfx/1",
		"id": "building_collapse_dust",
		"role": "impact_dust",
		"palette_id": "desert_armor",
		"seed": 6006,
		"game_feel": {
			"hit_flash_s": 0.0,
			"hit_flash_color": "#edd2ab",
			"hitstop_s": 0.0,
			"camera_kick_px": 5.5,
			"camera_kick_s": 0.35,
		},
		"nodes": [
			{
				"id": "dust_shockwave",
				"kind": "shockwave",
				"z_layer": "ground",
				"count": 1,
				"radius_px": 26.0,
				"pixel_size": 1,
				"outline_px": 1,
				"ramp": ["#edd2ab", "#d9b88c", "#a37f5a", "#6e6149"],
				"envelope": {"start_s": 0.0, "appear_s": 0.05, "climax_s": 0.18, "sustain_s": 0.42, "dissipate_s": 0.85},
			},
			{
				"id": "dust_skirt",
				"kind": "ring",
				"z_layer": "ground",
				"count": 1,
				"radius_px": 22.0,
				"pixel_size": 1,
				"outline_px": 1,
				"ramp": ["#cdc09e", "#afa07d", "#6e6149"],
				"envelope": {"start_s": 0.04, "appear_s": 0.12, "climax_s": 0.28, "sustain_s": 0.56, "dissipate_s": 0.96},
			},
			{
				"id": "dust_plume",
				"kind": "smoke",
				"z_layer": "over",
				"count": 22,
				"radius_px": 20.0,
				"pixel_size": 3,
				"outline_px": 1,
				"rise_px_s": 22.0,
				"ramp": ["#f7e5c8", "#d9b88c", "#afa07d", "#8e7e60", "#4f4534"],
				"envelope": {"start_s": 0.02, "appear_s": 0.14, "climax_s": 0.36, "sustain_s": 0.78, "dissipate_s": 1.35},
			},
			{
				"id": "rubble_chunks",
				"kind": "debris",
				"z_layer": "over",
				"count": 14,
				"radius_px": 22.0,
				"pixel_size": 2,
				"outline_px": 1,
				"speed_px_s": 62.0,
				"gravity_px_s2": 135.0,
				"ramp": ["#a37f5a", "#694e38", "#4f3b2c", "#382a20"],
				"envelope": {"start_s": 0.0, "appear_s": 0.05, "climax_s": 0.20, "sustain_s": 0.52, "dissipate_s": 0.92},
			},
		],
	},
}


# ---------------------------------------------------------------------------
# Internal static helper scope (usable from both outer script & inner class
# even after `class_name` is stripped by `engine/tileset_exporter.py`)
# ---------------------------------------------------------------------------


class _Core:
	static func is_finite_num(value: Variant) -> bool:
		if value is bool:
			return false
		if not (value is int or value is float):
			return false
		return is_finite(float(value))

	static func mul32(a: int, b: int) -> int:
		var ua: int = a & 0xFFFFFFFF
		var ub: int = b & 0xFFFFFFFF
		var a_lo: int = ua & 0xFFFF
		var a_hi: int = (ua >> 16) & 0xFFFF
		var b_lo: int = ub & 0xFFFF
		var b_hi: int = (ub >> 16) & 0xFFFF
		return ((a_lo * b_lo) + (((a_lo * b_hi + a_hi * b_lo) & 0xFFFF) << 16)) & 0xFFFFFFFF

	static func mulberry32_step(state: int) -> Dictionary:
		var s: int = state & 0xFFFFFFFF
		var a: int = (s + 0x6D2B79F5) & 0xFFFFFFFF
		var t: int = mul32(a ^ (a >> 15), 1 | a)
		t = ((t + mul32(t ^ (t >> 7), 61 | t)) ^ t) & 0xFFFFFFFF
		var u: int = (t ^ (t >> 14)) & 0xFFFFFFFF
		return {
			"state": a,
			"u32": u,
			"unit": float(u) / 4294967296.0,
		}

	static func eval_envelope(env: Dictionary, t: float) -> Dictionary:
		if env.is_empty() or not is_finite(t):
			return {"active": false, "stage": "idle", "alpha": 0.0, "scale": 0.0, "progress": 0.0}
		var vals: Array[float] = []
		for k in ENVELOPE_KEYS:
			if not env.has(k):
				return {"active": false, "stage": "idle", "alpha": 0.0, "scale": 0.0, "progress": 0.0}
			var v: Variant = env[k]
			if not is_finite_num(v):
				return {"active": false, "stage": "idle", "alpha": 0.0, "scale": 0.0, "progress": 0.0}
			vals.append(float(v))

		var start_s: float = vals[0]
		var appear_s: float = vals[1]
		var climax_s: float = vals[2]
		var sustain_s: float = vals[3]
		var dissipate_s: float = vals[4]

		if t < start_s:
			return {"active": false, "stage": "idle", "alpha": 0.0, "scale": 0.0, "progress": 0.0}
		if t > dissipate_s:
			return {"active": false, "stage": "done", "alpha": 0.0, "scale": 0.0, "progress": 1.0}

		var total: float = dissipate_s - start_s
		var progress: float = 1.0 if total <= 1e-9 else clampf((t - start_s) / total, 0.0, 1.0)
		if total <= 1e-9:
			return {"active": true, "stage": "climax", "alpha": 1.0, "scale": 1.0, "progress": 1.0}

		if t < appear_s:
			var span: float = appear_s - start_s
			var u: float = 1.0 if span <= 1e-9 else clampf((t - start_s) / span, 0.0, 1.0)
			var eased: float = u * (2.0 - u)
			return {
				"active": true,
				"stage": "appearance",
				"alpha": eased,
				"scale": 0.35 + 0.65 * eased,
				"progress": progress,
			}

		if t <= climax_s:
			var span: float = climax_s - appear_s
			var u: float = 1.0 if span <= 1e-9 else clampf((t - appear_s) / span, 0.0, 1.0)
			return {
				"active": true,
				"stage": "climax",
				"alpha": 1.0,
				"scale": 1.0 + 0.15 * sin(u * PI),
				"progress": progress,
			}

		if t <= sustain_s:
			var span: float = sustain_s - climax_s
			var u: float = 1.0 if span <= 1e-9 else clampf((t - climax_s) / span, 0.0, 1.0)
			return {
				"active": true,
				"stage": "sustain",
				"alpha": 1.0 - 0.15 * u,
				"scale": 1.0 - 0.05 * u,
				"progress": progress,
			}

		var span: float = dissipate_s - sustain_s
		var u: float = 1.0 if span <= 1e-9 else clampf((t - sustain_s) / span, 0.0, 1.0)
		var fade: float = (1.0 - u) * (1.0 - u)
		return {
			"active": true,
			"stage": "dissipation",
			"alpha": 0.85 * fade,
			"scale": 0.95 + 0.25 * u,
			"progress": progress,
		}


# ---------------------------------------------------------------------------
# Bit-exact 16-bit split `mulberry32` PRNG (parity with Python & JS)
# ---------------------------------------------------------------------------


static func _mul32(a: int, b: int) -> int:
	return _Core.mul32(a, b)


static func mulberry32_step(state: int) -> Dictionary:
	return _Core.mulberry32_step(state)


# ---------------------------------------------------------------------------
# Color parsing & Ottosson Oklab nearest-color snapping
# ---------------------------------------------------------------------------


static func _is_finite_num(value: Variant) -> bool:
	return _Core.is_finite_num(value)


static func _is_hex_char(code: int) -> bool:
	return (code >= 48 and code <= 57) or (code >= 65 and code <= 70) or (code >= 97 and code <= 102)


static func _parse_hex_color(raw: Variant) -> Dictionary:
	if not (raw is String):
		return {"ok": false}
	var s: String = (raw as String).strip_edges()
	if s.begins_with("#"):
		s = s.substr(1)
	if s.length() != 3 and s.length() != 6:
		return {"ok": false}
	for i in range(s.length()):
		if not _is_hex_char(s.unicode_at(i)):
			return {"ok": false}
	var h: String = s.to_lower()
	if h.length() == 3:
		h = h[0] + h[0] + h[1] + h[1] + h[2] + h[2]
	var norm: String = "#" + h
	var c: Color = Color.from_string(norm, Color.BLACK)
	return {"ok": true, "hex": norm, "color": c}


static func _parse_hex_palette(raw: Variant, max_colors: int = 64) -> Dictionary:
	var hexes: Array[String] = []
	var colors: PackedColorArray = PackedColorArray()
	var seen: Dictionary = {}
	var items: Array = []
	if raw is PackedStringArray:
		for s in (raw as PackedStringArray):
			items.append(s)
	elif raw is Array:
		items = raw
	elif raw is PackedColorArray:
		for c in (raw as PackedColorArray):
			if colors.size() >= max_colors:
				break
			var hx: String = "#" + c.to_html(false).to_lower()
			if not seen.has(hx):
				seen[hx] = true
				hexes.append(hx)
				colors.append(Color(c.r, c.g, c.b, 1.0))
		return {"hexes": hexes, "colors": colors}
	else:
		return {"hexes": hexes, "colors": colors}

	for item in items:
		if hexes.size() >= max_colors:
			break
		var parsed: Dictionary = _parse_hex_color(item)
		if bool(parsed.get("ok", false)):
			var hx: String = String(parsed["hex"])
			if not seen.has(hx):
				seen[hx] = true
				hexes.append(hx)
				colors.append(parsed["color"] as Color)
	return {"hexes": hexes, "colors": colors}


static func _srgb_channel_to_linear(c: float) -> float:
	var cc: float = clampf(c, 0.0, 1.0)
	if cc <= 0.04045:
		return cc / 12.92
	return pow((cc + 0.055) / 1.055, 2.4)


static func _cbrt_nonneg(x: float) -> float:
	if x <= 0.0:
		return 0.0
	return pow(x, 1.0 / 3.0)


static func _color_to_oklab(col: Color) -> Vector3:
	var r: float = _srgb_channel_to_linear(col.r)
	var g: float = _srgb_channel_to_linear(col.g)
	var b: float = _srgb_channel_to_linear(col.b)
	var l: float = _cbrt_nonneg(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
	var m: float = _cbrt_nonneg(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
	var s: float = _cbrt_nonneg(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
	var L: float = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s
	var A: float = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
	var B: float = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
	return Vector3(L, A, B)


static func _build_palette_oklab(pal_colors: PackedColorArray) -> Array[Vector3]:
	var labs: Array[Vector3] = []
	labs.resize(pal_colors.size())
	for i in range(pal_colors.size()):
		labs[i] = _color_to_oklab(pal_colors[i])
	return labs


static func _snap_ramp_oklab(
	ramp_hex: Array[String],
	pal_hex: Array[String],
	pal_colors: PackedColorArray,
	pal_lab: Array[Vector3],
) -> Dictionary:
	var out_hex: Array[String] = []
	var out_colors: PackedColorArray = PackedColorArray()
	if ramp_hex.is_empty():
		return {"hexes": out_hex, "colors": out_colors}
	if pal_colors.size() < 2 or pal_lab.size() < 2:
		for hx in ramp_hex:
			out_hex.append(hx)
			out_colors.append(Color.from_string(hx, Color.WHITE))
		return {"hexes": out_hex, "colors": out_colors}

	for hx in ramp_hex:
		var src_c: Color = Color.from_string(hx, Color.WHITE)
		var src_lab: Vector3 = _color_to_oklab(src_c)
		var best_idx: int = 0
		var best_d2: float = INF
		for i in range(pal_lab.size()):
			var d: Vector3 = src_lab - pal_lab[i]
			var d2: float = d.x * d.x + d.y * d.y + d.z * d.z
			if d2 < best_d2:
				best_d2 = d2
				best_idx = i
		out_hex.append(pal_hex[best_idx])
		out_colors.append(pal_colors[best_idx])
	return {"hexes": out_hex, "colors": out_colors}


static func get_builtin_palette_colors(palette_id: String) -> PackedColorArray:
	var key: String = palette_id.strip_edges()
	if not BUILTIN_PALETTES.has(key):
		key = key.to_lower()
	if not BUILTIN_PALETTES.has(key):
		return PackedColorArray()
	var list_raw: Variant = BUILTIN_PALETTES[key]
	var out: PackedColorArray = PackedColorArray()
	if list_raw is Array:
		for item in (list_raw as Array):
			out.append(Color.from_string(String(item), Color.WHITE))
	return out


static func _default_z_layer(kind: String) -> String:
	return "ground" if GROUND_DEFAULT_KINDS.has(kind) else "over"


static func _default_count_for_kind(kind: String) -> int:
	if kind == "light_pulse" or kind == "decal_scorch":
		return 0
	if kind == "flash" or kind == "ring" or kind == "shockwave":
		return 1
	return 8


static func get_preset_names() -> PackedStringArray:
	var out: PackedStringArray = PackedStringArray()
	for k in _BUILTIN_PRESETS.keys():
		out.append(String(k))
	return out


static func get_preset(preset_name: String) -> Dictionary:
	var key: String = preset_name.strip_edges()
	if not _BUILTIN_PRESETS.has(key):
		return {}
	return (_BUILTIN_PRESETS[key] as Dictionary).duplicate(true)


# ---------------------------------------------------------------------------
# 5-stage monotonic temporal envelope
# ---------------------------------------------------------------------------


static func eval_envelope(env: Dictionary, t: float) -> Dictionary:
	return _Core.eval_envelope(env, t)


# ---------------------------------------------------------------------------
# Validation & compilation
# ---------------------------------------------------------------------------


static func _compute_peak_specks(nodes: Array) -> int:
	if nodes.is_empty():
		return 0
	var events: Array[float] = []
	for node_v in nodes:
		var node: Dictionary = node_v
		var env: Dictionary = node["envelope"]
		var s: float = float(env["start_s"])
		var d: float = float(env["dissipate_s"])
		if not events.has(s):
			events.append(s)
		if not events.has(d):
			events.append(d)
	events.sort()
	var peak: int = 0
	for ts in events:
		var total: int = 0
		for node_v in nodes:
			var node: Dictionary = node_v
			var env: Dictionary = node["envelope"]
			if float(env["start_s"]) <= ts and ts <= float(env["dissipate_s"]):
				total += int(node.get("count", 0))
		if total > peak:
			peak = total
	return peak


static func _compute_total_duration(nodes: Array) -> float:
	var best: float = 0.0
	for node_v in nodes:
		var node: Dictionary = node_v
		var env: Dictionary = node["envelope"]
		var d: float = float(env["dissipate_s"])
		if d > best:
			best = d
	return best


static func _resolve_extends(spec: Dictionary) -> Dictionary:
	if not spec.has("extends") or spec["extends"] == null:
		return {"ok": true, "merged": spec.duplicate(true), "error": ""}
	var parent_raw: Variant = spec["extends"]
	if not (parent_raw is String) or not _BUILTIN_PRESETS.has(String(parent_raw)):
		return {
			"ok": false,
			"merged": {},
			"error": "Unknown extends preset '%s'" % str(parent_raw),
		}
	var parent_name: String = String(parent_raw)
	var merged: Dictionary = (_BUILTIN_PRESETS[parent_name] as Dictionary).duplicate(true)
	for key in spec.keys():
		if key == "extends":
			continue
		var val: Variant = spec[key]
		if key == "game_feel" and val is Dictionary and merged.has("game_feel") and merged["game_feel"] is Dictionary:
			var gf: Dictionary = (merged["game_feel"] as Dictionary).duplicate(true)
			for gk in (val as Dictionary).keys():
				gf[gk] = (val as Dictionary)[gk]
			merged["game_feel"] = gf
		elif val is Dictionary:
			merged[key] = (val as Dictionary).duplicate(true)
		elif val is Array:
			merged[key] = (val as Array).duplicate(true)
		else:
			merged[key] = val
	merged["extends"] = parent_name
	return {"ok": true, "merged": merged, "error": ""}


static func _empty_report(errors: Array, warnings: Array, degraded: bool, schema_notes: Array) -> Dictionary:
	return {
		"ok": false,
		"degraded": degraded,
		"palette_locked": false,
		"palette_id": "",
		"palette_source": "none",
		"schema_notes": schema_notes,
		"errors": errors,
		"warnings": warnings,
		"budget": {
			"node_count": 0,
			"max_nodes": MAX_NODES,
			"max_specks_per_node": MAX_SPECKS_PER_NODE,
			"peak_specks": 0,
			"total_peak_specks": 0,
			"max_total_peak_specks": MAX_TOTAL_PEAK_SPECKS,
			"total_duration_s": 0.0,
			"duration_s": 0.0,
			"max_duration_s": MAX_DURATION_S,
			"uses_light": false,
			"uses_shockwave": false,
			"vram_bytes": 0,
			"extra_dc": 0,
		},
	}


static func validate_and_compile(spec_or_preset: Variant) -> Dictionary:
	var errors: Array = []
	var warnings: Array = []
	var schema_notes: Array = []
	var degraded: bool = false

	var spec: Dictionary = {}
	if spec_or_preset is String:
		var pname: String = (spec_or_preset as String).strip_edges()
		if not _BUILTIN_PRESETS.has(pname):
			errors.append("Unknown VFX preset '%s'" % pname)
			return {"ok": false, "compiled": {}, "report": _empty_report(errors, warnings, false, schema_notes)}
		spec = (_BUILTIN_PRESETS[pname] as Dictionary).duplicate(true)
	elif spec_or_preset is Dictionary:
		spec = (spec_or_preset as Dictionary).duplicate(true)
	else:
		errors.append("spec_or_preset must be a preset name String or vsvfx/1 Dictionary")
		return {"ok": false, "compiled": {}, "report": _empty_report(errors, warnings, false, schema_notes)}

	var ext_res: Dictionary = _resolve_extends(spec)
	if not bool(ext_res["ok"]):
		errors.append(String(ext_res["error"]))
		return {"ok": false, "compiled": {}, "report": _empty_report(errors, warnings, false, schema_notes)}
	var merged: Dictionary = ext_res["merged"]

	var schema_val: Variant = merged.get("schema", VFX_SCHEMA)
	if not (schema_val is String) or String(schema_val) != VFX_SCHEMA:
		errors.append("Unsupported schema '%s'; expected '%s'" % [str(schema_val), VFX_SCHEMA])

	var role_val: Variant = merged.get("role")
	if not (role_val is String) or not VFX_ROLES.has(String(role_val)):
		errors.append("Invalid role '%s'" % str(role_val))
	var role: String = String(role_val) if role_val is String else ""

	var seed_val: int = 0
	var seed_raw: Variant = merged.get("seed", 0)
	if seed_raw is bool:
		errors.append("Invalid seed '%s'; expected integer" % str(seed_raw))
	elif seed_raw is int:
		seed_val = int(seed_raw) & 0xFFFFFFFF
	elif seed_raw is float:
		var sf: float = float(seed_raw)
		if is_finite(sf) and floor(sf) == sf and absf(sf) <= 9007199254740991.0:
			seed_val = int(sf) & 0xFFFFFFFF
		else:
			errors.append("Invalid seed '%s'; expected integer" % str(seed_raw))
	else:
		errors.append("Invalid seed '%s'; expected integer" % str(seed_raw))

	var asset_id: String = String(merged.get("id", role if not role.is_empty() else "vfx_effect")).strip_edges()
	if asset_id.is_empty():
		asset_id = "vfx_effect"

	# Palette resolution: palette_colors override > BUILTIN_PALETTES[palette_id]
	var palette_id: String = ""
	if merged.has("palette_id") and merged["palette_id"] != null:
		if not (merged["palette_id"] is String):
			errors.append("palette_id must be a String")
		else:
			palette_id = String(merged["palette_id"]).strip_edges()

	var pal_hex: Array[String] = []
	var pal_colors: PackedColorArray = PackedColorArray()
	var pal_lab: Array[Vector3] = []
	var palette_locked: bool = false
	var palette_source: String = "none"

	if merged.has("palette_colors") and merged["palette_colors"] != null:
		var pc_raw: Variant = merged["palette_colors"]
		if not (pc_raw is Array or pc_raw is PackedStringArray or pc_raw is PackedColorArray):
			errors.append("palette_colors must be an Array of hex color strings")
		else:
			var parsed_pal: Dictionary = _parse_hex_palette(pc_raw, 64)
			var ph: Array[String] = parsed_pal["hexes"]
			if ph.size() < 2:
				errors.append("palette_colors must contain at least 2 valid hex colors")
			else:
				pal_hex = ph
				pal_colors = parsed_pal["colors"]
				pal_lab = _build_palette_oklab(pal_colors)
				palette_locked = true
				palette_source = "override"
	elif not palette_id.is_empty():
		var lookup_id: String = palette_id
		if not BUILTIN_PALETTES.has(lookup_id):
			lookup_id = lookup_id.to_lower()
		if BUILTIN_PALETTES.has(lookup_id):
			var parsed_bi: Dictionary = _parse_hex_palette(BUILTIN_PALETTES[lookup_id], 64)
			pal_hex = parsed_bi["hexes"]
			pal_colors = parsed_bi["colors"]
			pal_lab = _build_palette_oklab(pal_colors)
			palette_id = lookup_id
			palette_locked = true
			palette_source = "builtin"
		else:
			degraded = true
			palette_locked = false
			palette_source = "unlocked"
			var note: String = "Unknown palette_id '%s' without palette_colors override; kept original ramp stops unlocked" % palette_id
			schema_notes.append(note)
			warnings.append(note)

	# game_feel validation
	var gf_out: Dictionary = {
		"hit_flash_s": 0.0,
		"hit_flash_color": DEFAULT_HIT_FLASH_HEX,
		"hit_flash_rgb": Color.from_string(DEFAULT_HIT_FLASH_HEX, Color(1.0, 0.97, 0.90, 1.0)),
		"hitstop_s": 0.0,
		"camera_kick_px": 0.0,
		"camera_kick_s": 0.0,
	}
	if merged.has("game_feel") and merged["game_feel"] != null:
		if not (merged["game_feel"] is Dictionary):
			errors.append("game_feel must be a Dictionary")
		else:
			var gf_raw: Dictionary = merged["game_feel"]
			var caps: Array = [
				["hit_flash_s", MAX_HIT_FLASH_S],
				["hitstop_s", MAX_HITSTOP_S],
				["camera_kick_px", MAX_CAMERA_KICK_PX],
				["camera_kick_s", MAX_CAMERA_KICK_S],
			]
			for pair in caps:
				var fn: String = String(pair[0])
				var max_v: float = float(pair[1])
				if not gf_raw.has(fn) or gf_raw[fn] == null:
					continue
				if not _is_finite_num(gf_raw[fn]):
					errors.append("game_feel.%s must be a finite number" % fn)
					continue
				var fv: float = float(gf_raw[fn])
				if fv < 0.0 or fv > max_v:
					var cl: float = clampf(fv, 0.0, max_v)
					gf_out[fn] = cl
					degraded = true
					schema_notes.append("Clamped game_feel.%s from %s to %s (range [0, %s])" % [fn, str(fv), str(cl), str(max_v)])
				else:
					gf_out[fn] = fv
			if gf_raw.has("hit_flash_color") and gf_raw["hit_flash_color"] != null:
				var pc: Dictionary = _parse_hex_color(gf_raw["hit_flash_color"])
				if not bool(pc["ok"]):
					errors.append("Invalid game_feel.hit_flash_color '%s'" % str(gf_raw["hit_flash_color"]))
				else:
					gf_out["hit_flash_color"] = String(pc["hex"])
					gf_out["hit_flash_rgb"] = pc["color"] as Color

	# nodes validation
	if not merged.has("nodes") or not (merged["nodes"] is Array) or (merged["nodes"] as Array).is_empty():
		errors.append("nodes must be a non-empty Array")
		return {"ok": false, "compiled": {}, "report": _empty_report(errors, warnings, degraded, schema_notes)}
	var nodes_raw: Array = merged["nodes"]
	if nodes_raw.size() > MAX_NODES:
		errors.append("nodes count %d exceeds max_nodes=%d" % [nodes_raw.size(), MAX_NODES])
		return {"ok": false, "compiled": {}, "report": _empty_report(errors, warnings, degraded, schema_notes)}

	var compiled_nodes: Array = []
	var seen_ids: Dictionary = {}
	var uses_light: bool = false
	var uses_shockwave: bool = false

	for idx in range(nodes_raw.size()):
		var prefix: String = "nodes[%d]" % idx
		if not (nodes_raw[idx] is Dictionary):
			errors.append("%s must be a Dictionary" % prefix)
			continue
		var node: Dictionary = nodes_raw[idx]

		var nid: String = String(node.get("id", "node_%d" % idx)).strip_edges()
		if nid.is_empty():
			nid = "node_%d" % idx
		if seen_ids.has(nid):
			errors.append("%s.id '%s' is duplicated" % [prefix, nid])
			continue
		seen_ids[nid] = true

		var kind_raw: Variant = node.get("kind")
		if not (kind_raw is String) or not VFX_NODE_KINDS.has(String(kind_raw)):
			errors.append("%s.kind '%s' invalid" % [prefix, str(kind_raw)])
			continue
		var kind: String = String(kind_raw)

		var z_layer: String = _default_z_layer(kind)
		if node.has("z_layer") and node["z_layer"] != null:
			if not (node["z_layer"] is String) or not VFX_Z_LAYERS.has(String(node["z_layer"])):
				errors.append("%s.z_layer '%s' invalid; expected 'over' or 'ground'" % [prefix, str(node["z_layer"])])
				continue
			z_layer = String(node["z_layer"])

		# Envelope validation
		if not node.has("envelope") or not (node["envelope"] is Dictionary):
			errors.append("%s.envelope must be a Dictionary" % prefix)
			continue
		var env_raw: Dictionary = node["envelope"]
		var env_vals: Array[float] = []
		var env_ok: bool = true
		for ek in ENVELOPE_KEYS:
			if not env_raw.has(ek):
				errors.append("%s.envelope.%s is required" % [prefix, ek])
				env_ok = false
				break
			if not _is_finite_num(env_raw[ek]):
				errors.append("%s.envelope.%s must be a finite number" % [prefix, ek])
				env_ok = false
				break
			var ev: float = float(env_raw[ek])
			if ev < 0.0:
				errors.append("%s.envelope.%s must be non-negative" % [prefix, ek])
				env_ok = false
				break
			env_vals.append(ev)
		if not env_ok:
			continue
		for ei in range(1, env_vals.size()):
			if env_vals[ei] < env_vals[ei - 1]:
				errors.append("%s.envelope must be monotonic" % prefix)
				env_ok = false
				break
		if not env_ok:
			continue

		if env_vals[4] > MAX_DURATION_S:
			var orig_end: float = env_vals[4]
			var scale: float = MAX_DURATION_S / orig_end
			for ei in range(5):
				env_vals[ei] = minf(MAX_DURATION_S, env_vals[ei] * scale)
			env_vals[4] = MAX_DURATION_S
			for ei in range(1, 5):
				if env_vals[ei] < env_vals[ei - 1]:
					env_vals[ei] = env_vals[ei - 1]
			degraded = true
			schema_notes.append("Scaled %s.envelope from %ss down to %ss" % [prefix, str(orig_end), str(MAX_DURATION_S)])

		var envelope: Dictionary = {
			"start_s": env_vals[0],
			"appear_s": env_vals[1],
			"climax_s": env_vals[2],
			"sustain_s": env_vals[3],
			"dissipate_s": env_vals[4],
		}

		# Count validation / soft clamping
		var count: int = _default_count_for_kind(kind)
		if node.has("count") and node["count"] != null:
			if not _is_finite_num(node["count"]):
				errors.append("%s.count must be a finite number" % prefix)
				continue
			var c_int: int = int(round(float(node["count"])))
			if c_int < 0 or c_int > MAX_SPECKS_PER_NODE:
				var cl_c: int = clampi(c_int, 0, MAX_SPECKS_PER_NODE)
				degraded = true
				schema_notes.append("Clamped %s.count from %d to %d (range [0, %d])" % [prefix, c_int, cl_c, MAX_SPECKS_PER_NODE])
				count = cl_c
			else:
				count = c_int

		# Ramp validation + Oklab palette lock
		var ramp_hex: Array[String] = []
		if not node.has("ramp") or node["ramp"] == null:
			ramp_hex = ["#ffffff", "#c0cbdc"]
			warnings.append("%s.ramp omitted; defaulted to ['#ffffff', '#c0cbdc']" % prefix)
		elif not (node["ramp"] is Array) or (node["ramp"] as Array).is_empty():
			errors.append("%s.ramp must be a non-empty Array of hex colors" % prefix)
			continue
		else:
			var r_arr: Array = node["ramp"]
			var bad_hex: bool = false
			for ci in range(r_arr.size()):
				var pc: Dictionary = _parse_hex_color(r_arr[ci])
				if not bool(pc["ok"]):
					errors.append("%s.ramp[%d] invalid hex color '%s'" % [prefix, ci, str(r_arr[ci])])
					bad_hex = true
					break
				ramp_hex.append(String(pc["hex"]))
			if bad_hex:
				continue
			if ramp_hex.size() > MAX_RAMP_STOPS:
				degraded = true
				schema_notes.append("Truncated %s.ramp from %d to %d stops" % [prefix, ramp_hex.size(), MAX_RAMP_STOPS])
				ramp_hex.resize(MAX_RAMP_STOPS)

		var ramp_orig: Array[String] = ramp_hex.duplicate()
		var snapped_hex: Array[String] = []
		var snapped_colors: PackedColorArray = PackedColorArray()
		if palette_locked and pal_colors.size() >= 2:
			var snapped: Dictionary = _snap_ramp_oklab(ramp_hex, pal_hex, pal_colors, pal_lab)
			snapped_hex = snapped["hexes"]
			snapped_colors = snapped["colors"]
		else:
			snapped_hex = ramp_hex.duplicate()
			for hx in snapped_hex:
				snapped_colors.append(Color.from_string(hx, Color.WHITE))

		# Geometry / motion numeric fields with soft bounds
		var radius_px: float = 12.0
		if node.has("radius_px") and node["radius_px"] != null:
			if not _is_finite_num(node["radius_px"]):
				errors.append("%s.radius_px must be a finite number" % prefix)
				continue
			radius_px = float(node["radius_px"])
			if radius_px < 1.0 or radius_px > MAX_RADIUS_PX:
				var cl_r: float = clampf(radius_px, 1.0, MAX_RADIUS_PX)
				degraded = true
				schema_notes.append("Clamped %s.radius_px from %s to %s" % [prefix, str(radius_px), str(cl_r)])
				radius_px = cl_r

		var pixel_size: int = 1
		if node.has("pixel_size") and node["pixel_size"] != null:
			if not _is_finite_num(node["pixel_size"]):
				errors.append("%s.pixel_size must be a finite number" % prefix)
				continue
			pixel_size = int(round(float(node["pixel_size"])))
			if pixel_size < 1 or pixel_size > MAX_PIXEL_SIZE:
				var cl_ps: int = clampi(pixel_size, 1, MAX_PIXEL_SIZE)
				degraded = true
				schema_notes.append("Clamped %s.pixel_size from %d to %d" % [prefix, pixel_size, cl_ps])
				pixel_size = cl_ps

		var outline_px: int = 0 if (kind == "light_pulse" or kind == "decal_scorch") else 1
		if node.has("outline_px") and node["outline_px"] != null:
			if not _is_finite_num(node["outline_px"]):
				errors.append("%s.outline_px must be a finite number" % prefix)
				continue
			outline_px = int(round(float(node["outline_px"])))
			if outline_px < 0 or outline_px > MAX_OUTLINE_PX:
				var cl_o: int = clampi(outline_px, 0, MAX_OUTLINE_PX)
				degraded = true
				schema_notes.append("Clamped %s.outline_px from %d to %d" % [prefix, outline_px, cl_o])
				outline_px = cl_o

		var entry: Dictionary = {
			"id": nid,
			"kind": kind,
			"z_layer": z_layer,
			"count": count,
			"radius_px": radius_px,
			"pixel_size": pixel_size,
			"outline_px": outline_px,
			"ramp": snapped_hex,
			"ramp_colors": snapped_colors,
			"ramp_original": ramp_orig,
			"envelope": envelope,
		}

		for opt_key in ["speed_px_s", "gravity_px_s2", "rise_px_s", "spread_deg"]:
			if node.has(opt_key) and node[opt_key] != null:
				if not _is_finite_num(node[opt_key]):
					errors.append("%s.%s must be a finite number" % [prefix, opt_key])
					break
				entry[opt_key] = float(node[opt_key])

		if node.has("offset_xy") and node["offset_xy"] != null:
			var oxy: Variant = node["offset_xy"]
			if oxy is Array and (oxy as Array).size() == 2 and _is_finite_num((oxy as Array)[0]) and _is_finite_num((oxy as Array)[1]):
				entry["offset_xy"] = Vector2(float((oxy as Array)[0]), float((oxy as Array)[1]))
			elif oxy is Vector2 and is_finite((oxy as Vector2).x) and is_finite((oxy as Vector2).y):
				entry["offset_xy"] = oxy as Vector2
			else:
				errors.append("%s.offset_xy must be a pair of finite numbers" % prefix)

		if kind == "light_pulse":
			uses_light = true
		elif kind == "shockwave":
			uses_shockwave = true

		compiled_nodes.append(entry)

	if not errors.is_empty():
		return {"ok": false, "compiled": {}, "report": _empty_report(errors, warnings, degraded, schema_notes)}

	# Enforce closed total_peak_specks <= MAX_TOTAL_PEAK_SPECKS (192)
	var peak_specks: int = _compute_peak_specks(compiled_nodes)
	if peak_specks > MAX_TOTAL_PEAK_SPECKS:
		var orig_peak: int = peak_specks
		while peak_specks > MAX_TOTAL_PEAK_SPECKS:
			var events: Array[float] = []
			for n_v in compiled_nodes:
				var nd: Dictionary = n_v
				var ev: Dictionary = nd["envelope"]
				if not events.has(float(ev["start_s"])):
					events.append(float(ev["start_s"]))
				if not events.has(float(ev["dissipate_s"])):
					events.append(float(ev["dissipate_s"]))
			events.sort()
			var worst_t: float = events[0]
			var worst_sum: int = -1
			for ts in events:
				var s_sum: int = 0
				for n_v in compiled_nodes:
					var nd: Dictionary = n_v
					var ev: Dictionary = nd["envelope"]
					if float(ev["start_s"]) <= ts and ts <= float(ev["dissipate_s"]):
						s_sum += int(nd["count"])
				if s_sum > worst_sum:
					worst_sum = s_sum
					worst_t = ts
			var victim_idx: int = -1
			var victim_cnt: int = 0
			for i in range(compiled_nodes.size()):
				var nd: Dictionary = compiled_nodes[i]
				var ev: Dictionary = nd["envelope"]
				if float(ev["start_s"]) <= worst_t and worst_t <= float(ev["dissipate_s"]):
					var cnt: int = int(nd["count"])
					var min_keep: int = 0 if (nd["kind"] == "light_pulse" or nd["kind"] == "decal_scorch") else 1
					if cnt > min_keep and cnt > victim_cnt:
						victim_cnt = cnt
						victim_idx = i
			if victim_idx < 0:
				for i in range(compiled_nodes.size()):
					var nd: Dictionary = compiled_nodes[i]
					var ev: Dictionary = nd["envelope"]
					if float(ev["start_s"]) <= worst_t and worst_t <= float(ev["dissipate_s"]):
						var cnt: int = int(nd["count"])
						if cnt > 0 and cnt > victim_cnt:
							victim_cnt = cnt
							victim_idx = i
			if victim_idx < 0:
				break
			var excess: int = worst_sum - MAX_TOTAL_PEAK_SPECKS
			var dec: int = maxi(1, mini(excess, victim_cnt))
			compiled_nodes[victim_idx]["count"] = maxi(0, victim_cnt - dec)
			peak_specks = _compute_peak_specks(compiled_nodes)
		degraded = true
		schema_notes.append("Reduced node counts so total_peak_specks dropped from %d to %d (budget <= %d)" % [orig_peak, peak_specks, MAX_TOTAL_PEAK_SPECKS])

	var duration_s: float = _compute_total_duration(compiled_nodes)
	var budget: Dictionary = {
		"node_count": compiled_nodes.size(),
		"max_nodes": MAX_NODES,
		"max_specks_per_node": MAX_SPECKS_PER_NODE,
		"peak_specks": peak_specks,
		"total_peak_specks": peak_specks,
		"max_total_peak_specks": MAX_TOTAL_PEAK_SPECKS,
		"total_duration_s": duration_s,
		"duration_s": duration_s,
		"max_duration_s": MAX_DURATION_S,
		"uses_light": uses_light,
		"uses_shockwave": uses_shockwave,
		"vram_bytes": 0,
		"extra_dc": 0,
	}

	var compiled: Dictionary = {
		"schema": VFX_SCHEMA,
		"id": asset_id,
		"role": role,
		"seed": seed_val,
		"palette_id": palette_id,
		"palette_locked": palette_locked,
		"palette_source": palette_source,
		"palette_colors": pal_hex,
		"game_feel": gf_out,
		"nodes": compiled_nodes,
		"budget": budget.duplicate(true),
	}
	if merged.has("extends"):
		compiled["extends"] = merged["extends"]

	var report: Dictionary = {
		"ok": true,
		"degraded": degraded,
		"palette_locked": palette_locked,
		"palette_id": palette_id,
		"palette_source": palette_source,
		"schema_notes": schema_notes,
		"errors": errors,
		"warnings": warnings,
		"budget": budget.duplicate(true),
	}
	return {"ok": true, "compiled": compiled, "report": report}


# ---------------------------------------------------------------------------
# Stateful deterministic VFX runtime instance
# ---------------------------------------------------------------------------


class VfxInstance extends RefCounted:
	var _compiled: Dictionary = {}
	var _nodes: Array = []
	var _origin: Vector2 = Vector2.ZERO
	var _ground_origin: Vector2 = Vector2.ZERO
	var _yaw_rad: float = 0.0
	var _elapsed: float = 0.0
	var _duration: float = 0.0
	var _finished: bool = false
	var _game_feel_fired: bool = false
	var _fired_nodes: Dictionary = {}
	var _particle_seeds: Array = []
	var _ground_prims: Array[Dictionary] = []
	var _over_prims: Array[Dictionary] = []

	func _init(
		p_compiled: Dictionary,
		p_origin_local_px: Vector2 = Vector2.ZERO,
		p_yaw_rad: float = 0.0,
		p_ground_origin_local_px: Vector2 = Vector2.ZERO,
	) -> void:
		_compiled = p_compiled.duplicate(true)
		_nodes = _compiled.get("nodes", []) if _compiled.get("nodes") is Array else []
		_origin = Vector2(
			p_origin_local_px.x if is_finite(p_origin_local_px.x) else 0.0,
			p_origin_local_px.y if is_finite(p_origin_local_px.y) else 0.0,
		)
		_ground_origin = Vector2(
			p_ground_origin_local_px.x if is_finite(p_ground_origin_local_px.x) else 0.0,
			p_ground_origin_local_px.y if is_finite(p_ground_origin_local_px.y) else 0.0,
		)
		_yaw_rad = p_yaw_rad if is_finite(p_yaw_rad) else 0.0

		var budget_v: Variant = _compiled.get("budget", {})
		if budget_v is Dictionary:
			_duration = float((budget_v as Dictionary).get("total_duration_s", (budget_v as Dictionary).get("duration_s", 0.0)))
		if not is_finite(_duration) or _duration < 0.0:
			_duration = 0.0

		_precompute_particle_specs()
		_rebuild_primitives()

	func _precompute_particle_specs() -> void:
		_particle_seeds.clear()
		var base_seed: int = int(_compiled.get("seed", 0)) & 0xFFFFFFFF
		for ni in range(_nodes.size()):
			var node: Dictionary = _nodes[ni]
			var kind: String = String(node.get("kind", ""))
			var count: int = maxi(0, int(node.get("count", 0)))
			var spread_deg: float = float(node.get("spread_deg", 360.0)) if node.has("spread_deg") else 360.0
			var spread_rad: float = deg_to_rad(clampf(spread_deg, 1.0, 360.0))
			var use_cone: bool = node.has("spread_deg") and spread_deg < 359.0
			var st: int = (base_seed ^ _Core.mul32(ni + 1, 0x9E3779B1)) & 0xFFFFFFFF
			var specs: Array = []
			for _pi in range(count):
				var r0: Dictionary = _Core.mulberry32_step(st)
				st = int(r0["state"])
				var u0: float = float(r0["unit"])
				var r1: Dictionary = _Core.mulberry32_step(st)
				st = int(r1["state"])
				var u1: float = float(r1["unit"])
				var r2: Dictionary = _Core.mulberry32_step(st)
				st = int(r2["state"])
				var u2: float = float(r2["unit"])
				var r3: Dictionary = _Core.mulberry32_step(st)
				st = int(r3["state"])
				var u3: float = float(r3["unit"])
				var ang: float = (_yaw_rad + (u0 - 0.5) * spread_rad) if use_cone else (u0 * TAU + _yaw_rad)
				var spd_mul: float = 0.35 + 0.80 * u1
				var jit: float = (u2 - 0.5) * 5.0
				var rad_mul: float = u2
				if kind == "smoke":
					spd_mul = 0.6 + 0.6 * u1
				specs.append({
					"ang": ang,
					"spd_mul": spd_mul,
					"col_jit": u2 * 0.25,
					"fade_roll": u3,
					"rad_mul": rad_mul,
					"arc_jit": jit,
				})
			_particle_seeds.append(specs)

	func _sample_ramp(node: Dictionary, u: float) -> Color:
		var ramp_v: Variant = node.get("ramp_colors")
		if ramp_v is PackedColorArray and (ramp_v as PackedColorArray).size() > 0:
			var arr: PackedColorArray = ramp_v
			var idx: int = clampi(int(round(clampf(u, 0.0, 1.0) * float(arr.size() - 1))), 0, arr.size() - 1)
			return arr[idx]
		return Color.WHITE

	func _rebuild_primitives() -> void:
		_ground_prims.clear()
		_over_prims.clear()
		if _finished:
			return
		for ni in range(_nodes.size()):
			var node: Dictionary = _nodes[ni]
			var env: Dictionary = node["envelope"]
			var ev: Dictionary = _Core.eval_envelope(env, _elapsed)
			if not bool(ev["active"]) or float(ev["alpha"]) <= 0.01:
				continue

			var kind: String = String(node.get("kind", ""))
			if kind == "light_pulse" or kind == "decal_scorch":
				continue

			var z_layer: String = String(node.get("z_layer", "over"))
			var target: Array[Dictionary] = _ground_prims if z_layer == "ground" else _over_prims
			var base_origin: Vector2 = _ground_origin if z_layer == "ground" else _origin
			var offset_xy: Vector2 = node.get("offset_xy", Vector2.ZERO) if node.get("offset_xy") is Vector2 else Vector2.ZERO
			var ncx: float = base_origin.x + offset_xy.x
			var ncy: float = base_origin.y + offset_xy.y
			var radius: float = float(node.get("radius_px", 12.0))
			var ps: int = maxi(1, int(node.get("pixel_size", 1)))
			var outline_px: int = maxi(0, int(node.get("outline_px", 0)))
			var outline_col: Color = DEFAULT_INK_OUTLINE if outline_px > 0 else Color(0.0, 0.0, 0.0, 0.0)
			var prog: float = float(ev["progress"])
			var alpha: float = clampf(float(ev["alpha"]), 0.0, 1.0)
			var sc: float = float(ev["scale"])
			var col: Color = _sample_ramp(node, prog)
			var dt_local: float = maxf(0.0, _elapsed - float(env["start_s"]))
			var pspecs: Array = _particle_seeds[ni] if ni < _particle_seeds.size() else []

			if kind == "flash":
				var r: int = maxi(1, roundi(radius * sc * maxf(0.25, alpha)))
				target.append({
					"kind": "flash",
					"x": roundi(ncx),
					"y": roundi(ncy),
					"size": maxi(1, ps),
					"radius": r,
					"angle": _yaw_rad,
					"spread": 0.0,
					"color": col,
					"outline": outline_col,
					"alpha": alpha,
				})
			elif kind == "ring" or kind == "shockwave":
				var cur_r: int = maxi(2, roundi(radius * (0.20 + 0.80 * prog)))
				target.append({
					"kind": kind,
					"x": roundi(ncx),
					"y": roundi(ncy),
					"size": maxi(1, ps),
					"radius": cur_r,
					"angle": _yaw_rad,
					"spread": 0.0,
					"color": col,
					"outline": outline_col,
					"alpha": alpha,
				})
			elif kind == "arc":
				var spread_rad: float = deg_to_rad(float(node.get("spread_deg", 360.0)))
				for pi in range(pspecs.size()):
					var ps_d: Dictionary = pspecs[pi]
					var ang: float = float(ps_d["ang"])
					var seg_len: float = radius * (0.35 + 0.65 * prog)
					var acol: Color = _sample_ramp(node, clampf(prog * 0.4 + float(ps_d["col_jit"]) * 2.4, 0.0, 1.0))
					target.append({
						"kind": "arc",
						"x": roundi(ncx + cos(ang) * seg_len * 0.5),
						"y": roundi(ncy + sin(ang) * seg_len * 0.5),
						"size": ps,
						"radius": maxi(2, roundi(seg_len)),
						"angle": ang,
						"spread": spread_rad,
						"color": acol,
						"outline": outline_col,
						"alpha": alpha,
					})
			else:
				# burst, smoke, debris, trail
				var speed: float = float(node.get("speed_px_s", 55.0)) * 0.35
				var grav: float = float(node.get("gravity_px_s2", 40.0 if kind == "debris" else 0.0)) * 0.25
				var rise: float = float(node.get("rise_px_s", 22.0 if kind == "smoke" else 0.0)) * 0.45
				var spread_deg: float = float(node.get("spread_deg", 360.0))
				for pi in range(pspecs.size()):
					var ps_d: Dictionary = pspecs[pi]
					if alpha < 0.30 and float(ps_d["fade_roll"]) > alpha * 2.5:
						continue
					var ang: float = float(ps_d["ang"])
					var spd: float = speed * float(ps_d["spd_mul"])
					var pcol: Color = _sample_ramp(node, clampf(prog * 0.8 + float(ps_d["col_jit"]), 0.0, 1.0))
					var px: float = ncx
					var py: float = ncy
					var sz: int = ps
					if kind == "smoke":
						var rad0: float = float(ps_d["rad_mul"]) * minf(radius * 0.45, 9.0)
						px = ncx + cos(ang) * (rad0 + prog * 5.0)
						py = ncy + sin(ang) * (rad0 * 0.5) - dt_local * rise * float(ps_d["spd_mul"])
						sz = maxi(1, roundi(float(ps) * (0.7 + 0.7 * sc)))
					elif kind == "trail":
						px = ncx + cos(ang) * minf(radius, 18.0) * prog
						py = ncy + sin(ang) * minf(radius, 18.0) * prog
					else:
						px = ncx + cos(ang) * spd * dt_local
						py = ncy + sin(ang) * spd * dt_local + 0.5 * grav * dt_local * dt_local
					target.append({
						"kind": kind,
						"x": roundi(px),
						"y": roundi(py),
						"size": sz,
						"radius": sz,
						"angle": ang,
						"spread": deg_to_rad(spread_deg),
						"color": pcol,
						"outline": outline_col,
						"alpha": alpha,
					})

	func pop_due_events(t_now: float = -1.0) -> Array[Dictionary]:
		var out: Array[Dictionary] = []
		var t_check: float = _elapsed if (t_now < 0.0 or not is_finite(t_now)) else maxf(0.0, t_now)
		if not _game_feel_fired and t_check >= 0.0:
			_game_feel_fired = true
			var gf_v: Variant = _compiled.get("game_feel", {})
			if gf_v is Dictionary:
				var gf: Dictionary = gf_v
				var flash_s: float = float(gf.get("hit_flash_s", 0.0))
				var stop_s: float = float(gf.get("hitstop_s", 0.0))
				var kick_px: float = float(gf.get("camera_kick_px", 0.0))
				var kick_s: float = float(gf.get("camera_kick_s", 0.0))
				if flash_s > 0.0 or stop_s > 0.0 or kick_px > 0.0:
					var flash_col: Color = gf.get("hit_flash_rgb", Color(1.0, 0.97, 0.90, 1.0)) if gf.get("hit_flash_rgb") is Color else Color(1.0, 0.97, 0.90, 1.0)
					out.append({
						"kind": "game_feel",
						"hit_flash_s": flash_s,
						"hit_flash_color": flash_col,
						"hitstop_s": stop_s,
						"camera_kick_px": kick_px,
						"camera_kick_s": kick_s,
						"t": t_check,
					})

		for ni in range(_nodes.size()):
			var node: Dictionary = _nodes[ni]
			var nid: String = String(node.get("id", "node_%d" % ni))
			if _fired_nodes.has(nid):
				continue
			var kind: String = String(node.get("kind", ""))
			if kind != "shockwave" and kind != "decal_scorch" and kind != "light_pulse":
				continue
			var env: Dictionary = node["envelope"]
			var start_s: float = float(env["start_s"])
			if start_s <= t_check + 1e-6:
				_fired_nodes[nid] = true
				var radius_px: float = float(node.get("radius_px", 12.0))
				var col0: Color = _sample_ramp(node, 0.0)
				if kind == "shockwave":
					out.append({
						"kind": "shockwave",
						"id": nid,
						"z_layer": "ground",
						"radius_px": radius_px,
						"power": maxf(1.5, radius_px * 0.12),
						"speed": maxf(45.0, radius_px * 3.8),
						"width": maxf(6.0, radius_px * 0.45),
						"decay": 1.65,
						"color": col0,
						"t": t_check,
					})
				elif kind == "decal_scorch":
					out.append({
						"kind": "decal_scorch",
						"id": nid,
						"z_layer": "ground",
						"radius_px": radius_px,
						"radius_vox": clampf(radius_px * 0.85, 2.0, 48.0),
						"strength": 0.78,
						"color": col0,
						"t": t_check,
					})
				elif kind == "light_pulse":
					var dur_s: float = maxf(0.05, float(env["dissipate_s"]) - start_s)
					out.append({
						"kind": "light_pulse",
						"id": nid,
						"z_layer": String(node.get("z_layer", "over")),
						"radius_px": radius_px,
						"radius_vox": maxf(8.0, radius_px * 1.4),
						"color": col0,
						"intensity": 1.65,
						"duration_s": dur_s,
						"t": t_check,
					})
		return out

	func step(dt: float) -> void:
		if _finished:
			return
		if not is_finite(dt) or dt <= 0.0:
			return
		var safe_dt: float = minf(dt, MAX_DURATION_S + 1.0)
		_elapsed += safe_dt
		if _elapsed > _duration + 1e-6:
			_elapsed = _duration
			_finished = true
			_ground_prims.clear()
			_over_prims.clear()
			return
		_rebuild_primitives()

	func get_draw_primitives(z_layer: String) -> Array[Dictionary]:
		if z_layer == "ground":
			return _ground_prims
		return _over_prims

	func is_finished() -> bool:
		return _finished

	func get_active_count() -> int:
		if _finished:
			return 0
		return _ground_prims.size() + _over_prims.size()


static func create_instance(
	compiled: Dictionary,
	origin_local_px: Vector2 = Vector2.ZERO,
	yaw_rad: float = 0.0,
	ground_origin_local_px: Vector2 = Vector2.ZERO,
) -> RefCounted:
	return VfxInstance.new(compiled, origin_local_px, yaw_rad, ground_origin_local_px)
