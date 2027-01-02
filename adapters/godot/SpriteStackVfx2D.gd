@tool
class_name SpriteStackVfx2D
extends RefCounted

## VoxelStack Studio v1.6.8 — Declarative Pixel-Art VFX Compiler & Executor (`vsvfx/1`)
##
## Clean-room architecture inspired by:
##   - `OpenDCAI/GameFactory-3A` (Apache-2.0): declarative effect-tree schema with closed
##     role/node vocabularies, 5-stage monotonic temporal envelope
##     (`start_s -> appear_s -> climax_s -> sustain_s -> dissipate_s`), and explicit
##     `degraded` / `schema_notes` verification reporting alongside closed budgets.
##   - `patch-gg/pixelfx` (MIT): pixel-art ramp fitting, Bayer 4x4 screen-door fading,
##     behind-ink additive glow halos, easing curves, seamless anti-blink loops, and
##     performance choreography (`act`).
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
	"melee_slash",
	"magic_burst",
	"loop_ambient",
	"weather",
	"ui_feedback",
]

const VFX_FADE_MODES: PackedStringArray = ["alpha", "bayer4", "shrink"]

const VFX_EASE_MODES: PackedStringArray = [
	"linear",
	"outQuad",
	"outQuart",
	"outExpo",
	"inBack",
	"outBounce",
]

const BAYER4: PackedInt32Array = [
	0, 8, 2, 10,
	12, 4, 14, 6,
	3, 11, 1, 9,
	15, 7, 13, 5,
]

const VFX_RAMPS: Dictionary = {
	"fire": ["#fff7d6", "#fee761", "#f77622", "#be4a2f", "#5e1c1c"],
	"ember": ["#fee761", "#feae34", "#f77622", "#be4a2f", "#3e2731"],
	"lava": ["#fff1a8", "#feae34", "#e43b44", "#a22633", "#3e2731"],
	"smoke": ["#ead4aa", "#c0cbdc", "#8b9bb4", "#5a6988", "#262b44"],
	"dust": ["#f7e5c8", "#d9b88c", "#afa07d", "#8e7e60", "#4f4534"],
	"ice": ["#ffffff", "#c7f2ff", "#2ce8f5", "#0099db", "#124e89"],
	"water": ["#ffffff", "#c0cbdc", "#2ce8f5", "#0099db", "#124e89"],
	"electric": ["#ffffff", "#c7dbff", "#94c4db", "#7a95cc", "#364570"],
	"volt": ["#ffffff", "#fee761", "#feae34", "#2ce8f5", "#124e89"],
	"poison": ["#d8ff8a", "#63c74d", "#3e8948", "#265c42", "#193c3e"],
	"holy": ["#ffffff", "#fff7d6", "#fee761", "#feae34", "#d77643"],
	"heal": ["#ffffff", "#c6ffb3", "#63c74d", "#3e8948", "#265c42"],
	"arcane": ["#f2dcff", "#c7dbff", "#9183cf", "#7264ad", "#3d3466"],
	"shadow": ["#b55088", "#68386c", "#3a4466", "#262b44", "#181425"],
	"blood": ["#f6757a", "#e43b44", "#a22633", "#733e39", "#3e2731"],
	"earth": ["#ead4aa", "#e4a672", "#b86f50", "#733e39", "#3e2731"],
	"stone": ["#ffffff", "#c0cbdc", "#8b9bb4", "#5a6988", "#3a4466"],
	"gold": ["#ffffff", "#fee761", "#feae34", "#d77643", "#733e39"],
	"leaf": ["#d8ff8a", "#63c74d", "#3e8948", "#265c42", "#193c3e"],
	"neon": ["#ff77a8", "#ff0044", "#b55088", "#68386c", "#262b44"],
	"cyber": ["#c7dbff", "#94c4db", "#719fb8", "#547c96", "#294052"],
	"plasma": ["#ffffff", "#f6757a", "#b55088", "#68386c", "#262b44"],
	"frost": ["#ffffff", "#c0cbdc", "#2ce8f5", "#5a6988", "#3a4466"],
	"acid": ["#fee761", "#63c74d", "#3e8948", "#265c42", "#181425"],
	"steam": ["#ffffff", "#c0cbdc", "#8b9bb4", "#5a6988"],
}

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

const _SPECK_KINDS: PackedStringArray = ["burst", "smoke", "debris", "trail", "arc"]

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
const MAX_GLOW_K: float = 1.5
const MAX_ACT_HITS: int = 8
const MAX_FADE_OUT_S: float = 2.0
const MIN_LOOP_PERIOD_S: float = 0.05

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


## 18 extended `vsvfx/1` presets (9 seamless loops + 9 one-shots) mirroring `engine/vfx_tree.py`
const VFX_EXTENDED_PRESETS: Dictionary = {
	"fire_torch": {
		"schema": "vsvfx/1",
		"id": "fire_torch",
		"role": "loop_ambient",
		"palette_id": "endesga32",
		"seed": 7001,
		"loop": true,
		"loop_period_s": 1.2,
		"fade_out_s": 0.25,
		"nodes": [
			{
				"id": "torch_core",
				"kind": "flash",
				"z_layer": "over",
				"count": 1,
				"radius_px": 5.0,
				"pixel_size": 1,
				"outline_px": 1,
				"fade_mode": "bayer4",
				"glow_k": 0.45,
				"ramp": ["#ffffff", "#fee761", "#f77622", "#be4a2f"],
				"envelope": {"start_s": 0.0, "appear_s": 0.1, "climax_s": 0.4, "sustain_s": 0.8, "dissipate_s": 1.2},
			},
			{
				"id": "torch_flames",
				"kind": "smoke",
				"z_layer": "over",
				"count": 10,
				"radius_px": 6.0,
				"pixel_size": 2,
				"outline_px": 1,
				"rise_px_s": 22.0,
				"fade_mode": "bayer4",
				"glow_k": 0.35,
				"ramp": ["#fee761", "#feae34", "#f77622", "#be4a2f"],
				"envelope": {"start_s": 0.0, "appear_s": 0.1, "climax_s": 0.4, "sustain_s": 0.8, "dissipate_s": 1.2},
			},
			{
				"id": "torch_sparks",
				"kind": "burst",
				"z_layer": "over",
				"count": 6,
				"radius_px": 10.0,
				"pixel_size": 2,
				"outline_px": 0,
				"speed_px_s": 16.0,
				"gravity_px_s2": -18.0,
				"fade_mode": "bayer4",
				"ramp": ["#ffffff", "#fee761", "#f77622"],
				"envelope": {"start_s": 0.0, "appear_s": 0.1, "climax_s": 0.45, "sustain_s": 0.85, "dissipate_s": 1.2},
			},
		],
	},
	"poison_cloud": {
		"schema": "vsvfx/1",
		"id": "poison_cloud",
		"role": "smoke_plume",
		"palette_id": "endesga32",
		"seed": 7002,
		"loop": true,
		"loop_period_s": 1.6,
		"fade_out_s": 0.30,
		"nodes": [
			{
				"id": "poison_pool",
				"kind": "ring",
				"z_layer": "ground",
				"count": 1,
				"radius_px": 12.0,
				"pixel_size": 2,
				"outline_px": 1,
				"fade_mode": "bayer4",
				"ramp": ["#63c74d", "#3e8948", "#265c42", "#193c3e"],
				"envelope": {"start_s": 0.0, "appear_s": 0.2, "climax_s": 0.6, "sustain_s": 1.1, "dissipate_s": 1.6},
			},
			{
				"id": "poison_puffs",
				"kind": "smoke",
				"z_layer": "over",
				"count": 12,
				"radius_px": 10.0,
				"pixel_size": 2,
				"outline_px": 1,
				"rise_px_s": 12.0,
				"fade_mode": "bayer4",
				"ramp": ["#63c74d", "#3e8948", "#265c42", "#193c3e"],
				"envelope": {"start_s": 0.0, "appear_s": 0.2, "climax_s": 0.6, "sustain_s": 1.1, "dissipate_s": 1.6},
			},
		],
	},
	"heal_aura": {
		"schema": "vsvfx/1",
		"id": "heal_aura",
		"role": "heal_shimmer",
		"palette_id": "endesga32",
		"seed": 7003,
		"loop": true,
		"loop_period_s": 1.4,
		"fade_out_s": 0.25,
		"nodes": [
			{
				"id": "heal_ring",
				"kind": "ring",
				"z_layer": "ground",
				"count": 1,
				"radius_px": 12.0,
				"pixel_size": 2,
				"outline_px": 1,
				"fade_mode": "bayer4",
				"glow_k": 0.40,
				"ramp": ["#ffffff", "#63c74d", "#3e8948", "#265c42"],
				"envelope": {"start_s": 0.0, "appear_s": 0.15, "climax_s": 0.55, "sustain_s": 1.0, "dissipate_s": 1.4},
			},
			{
				"id": "heal_motes",
				"kind": "smoke",
				"z_layer": "over",
				"count": 10,
				"radius_px": 10.0,
				"pixel_size": 2,
				"outline_px": 1,
				"rise_px_s": 18.0,
				"fade_mode": "bayer4",
				"glow_k": 0.35,
				"ramp": ["#ffffff", "#63c74d", "#3e8948"],
				"envelope": {"start_s": 0.0, "appear_s": 0.15, "climax_s": 0.55, "sustain_s": 1.0, "dissipate_s": 1.4},
			},
		],
	},
	"rain_splashes": {
		"schema": "vsvfx/1",
		"id": "rain_splashes",
		"role": "weather",
		"palette_id": "endesga32",
		"seed": 7004,
		"loop": true,
		"loop_period_s": 1.2,
		"fade_out_s": 0.20,
		"nodes": [
			{
				"id": "rain_ring",
				"kind": "ring",
				"z_layer": "ground",
				"count": 1,
				"radius_px": 13.0,
				"pixel_size": 2,
				"outline_px": 0,
				"ramp": ["#ffffff", "#c0cbdc", "#2ce8f5", "#0099db"],
				"envelope": {"start_s": 0.0, "appear_s": 0.1, "climax_s": 0.45, "sustain_s": 0.85, "dissipate_s": 1.2},
			},
			{
				"id": "rain_drops",
				"kind": "burst",
				"z_layer": "over",
				"count": 8,
				"radius_px": 12.0,
				"pixel_size": 2,
				"outline_px": 0,
				"speed_px_s": 14.0,
				"gravity_px_s2": 32.0,
				"ramp": ["#ffffff", "#c0cbdc", "#2ce8f5", "#0099db"],
				"envelope": {"start_s": 0.0, "appear_s": 0.1, "climax_s": 0.45, "sustain_s": 0.85, "dissipate_s": 1.2},
			},
		],
	},
	"ember_drift": {
		"schema": "vsvfx/1",
		"id": "ember_drift",
		"role": "loop_ambient",
		"palette_id": "endesga32",
		"seed": 7005,
		"loop": true,
		"loop_period_s": 1.6,
		"fade_out_s": 0.30,
		"nodes": [
			{
				"id": "ember_glow",
				"kind": "flash",
				"z_layer": "over",
				"count": 1,
				"radius_px": 4.0,
				"pixel_size": 1,
				"outline_px": 1,
				"fade_mode": "bayer4",
				"glow_k": 0.35,
				"ramp": ["#fee761", "#feae34", "#f77622", "#be4a2f"],
				"envelope": {"start_s": 0.0, "appear_s": 0.2, "climax_s": 0.6, "sustain_s": 1.1, "dissipate_s": 1.6},
			},
			{
				"id": "ember_motes",
				"kind": "smoke",
				"z_layer": "over",
				"count": 12,
				"radius_px": 10.0,
				"pixel_size": 2,
				"outline_px": 1,
				"rise_px_s": 14.0,
				"fade_mode": "bayer4",
				"glow_k": 0.35,
				"ramp": ["#fee761", "#feae34", "#f77622", "#be4a2f"],
				"envelope": {"start_s": 0.0, "appear_s": 0.2, "climax_s": 0.6, "sustain_s": 1.1, "dissipate_s": 1.6},
			},
		],
	},
	"lava_bubble": {
		"schema": "vsvfx/1",
		"id": "lava_bubble",
		"role": "loop_ambient",
		"palette_id": "endesga32",
		"seed": 7006,
		"loop": true,
		"loop_period_s": 1.4,
		"fade_out_s": 0.25,
		"nodes": [
			{
				"id": "lava_ring",
				"kind": "ring",
				"z_layer": "ground",
				"count": 1,
				"radius_px": 12.0,
				"pixel_size": 2,
				"outline_px": 1,
				"glow_k": 0.40,
				"ramp": ["#feae34", "#f77622", "#e43b44", "#a22633"],
				"envelope": {"start_s": 0.0, "appear_s": 0.15, "climax_s": 0.5, "sustain_s": 1.0, "dissipate_s": 1.4},
			},
			{
				"id": "lava_core",
				"kind": "flash",
				"z_layer": "over",
				"count": 1,
				"radius_px": 5.0,
				"pixel_size": 1,
				"outline_px": 1,
				"glow_k": 0.40,
				"ramp": ["#fee761", "#feae34", "#e43b44", "#a22633"],
				"envelope": {"start_s": 0.0, "appear_s": 0.15, "climax_s": 0.5, "sustain_s": 1.0, "dissipate_s": 1.4},
			},
		],
	},
	"leaf_gust": {
		"schema": "vsvfx/1",
		"id": "leaf_gust",
		"role": "weather",
		"palette_id": "endesga32",
		"seed": 7007,
		"loop": true,
		"loop_period_s": 1.6,
		"fade_out_s": 0.30,
		"nodes": [
			{
				"id": "gust_ring",
				"kind": "ring",
				"z_layer": "ground",
				"count": 1,
				"radius_px": 13.0,
				"pixel_size": 2,
				"outline_px": 0,
				"ramp": ["#ead4aa", "#c0cbdc", "#8b9bb4"],
				"envelope": {"start_s": 0.0, "appear_s": 0.2, "climax_s": 0.6, "sustain_s": 1.1, "dissipate_s": 1.6},
			},
			{
				"id": "leaves",
				"kind": "smoke",
				"z_layer": "over",
				"count": 10,
				"radius_px": 11.0,
				"pixel_size": 2,
				"outline_px": 1,
				"rise_px_s": 10.0,
				"ramp": ["#63c74d", "#3e8948", "#265c42", "#193c3e"],
				"envelope": {"start_s": 0.0, "appear_s": 0.2, "climax_s": 0.6, "sustain_s": 1.1, "dissipate_s": 1.6},
			},
		],
	},
	"steam_vent": {
		"schema": "vsvfx/1",
		"id": "steam_vent",
		"role": "smoke_plume",
		"palette_id": "endesga32",
		"seed": 7008,
		"loop": true,
		"loop_period_s": 1.6,
		"fade_out_s": 0.25,
		"nodes": [
			{
				"id": "vent_ring",
				"kind": "ring",
				"z_layer": "ground",
				"count": 1,
				"radius_px": 12.0,
				"pixel_size": 2,
				"outline_px": 1,
				"fade_mode": "bayer4",
				"ramp": ["#ffffff", "#c0cbdc", "#8b9bb4", "#5a6988"],
				"envelope": {"start_s": 0.0, "appear_s": 0.16, "climax_s": 0.56, "sustain_s": 1.12, "dissipate_s": 1.6},
			},
			{
				"id": "steam_puffs",
				"kind": "smoke",
				"z_layer": "over",
				"count": 12,
				"radius_px": 8.0,
				"pixel_size": 2,
				"outline_px": 1,
				"rise_px_s": 14.0,
				"fade_mode": "bayer4",
				"ramp": ["#ffffff", "#c0cbdc", "#8b9bb4", "#5a6988"],
				"envelope": {"start_s": 0.0, "appear_s": 0.16, "climax_s": 0.56, "sustain_s": 1.12, "dissipate_s": 1.6},
			},
		],
	},
	"portal_vortex": {
		"schema": "vsvfx/1",
		"id": "portal_vortex",
		"role": "aura_ring",
		"palette_id": "cyber_neon",
		"seed": 7009,
		"loop": true,
		"loop_period_s": 1.6,
		"fade_out_s": 0.30,
		"nodes": [
			{
				"id": "vortex_ring",
				"kind": "ring",
				"z_layer": "ground",
				"count": 1,
				"radius_px": 15.0,
				"pixel_size": 2,
				"outline_px": 1,
				"fade_mode": "bayer4",
				"glow_k": 0.50,
				"ramp": ["#c7dbff", "#9183cf", "#7264ad", "#3d3466"],
				"envelope": {"start_s": 0.0, "appear_s": 0.2, "climax_s": 0.6, "sustain_s": 1.1, "dissipate_s": 1.6},
			},
			{
				"id": "vortex_core",
				"kind": "flash",
				"z_layer": "over",
				"count": 1,
				"radius_px": 5.0,
				"pixel_size": 1,
				"outline_px": 1,
				"fade_mode": "bayer4",
				"glow_k": 0.50,
				"ramp": ["#c7dbff", "#9cb7e6", "#9183cf", "#564a8a"],
				"envelope": {"start_s": 0.0, "appear_s": 0.2, "climax_s": 0.6, "sustain_s": 1.1, "dissipate_s": 1.6},
			},
		],
	},
	"frost_nova": {
		"schema": "vsvfx/1",
		"id": "frost_nova",
		"role": "magic_burst",
		"palette_id": "endesga32",
		"seed": 8001,
		"loop": false,
		"act": {
			"windup_s": 0.05,
			"release_s": 0.12,
			"recovery_s": 0.42,
			"hits": [
				{"t_s": 0.12, "tag": "freeze_pulse", "freeze_s": 0.04, "flash_s": 0.08, "flash_color": "#c0cbdc", "kick_px": 2.5, "kick_s": 0.16},
			],
		},
		"nodes": [
			{
				"id": "frost_ring",
				"kind": "ring",
				"z_layer": "ground",
				"count": 1,
				"radius_px": 18.0,
				"pixel_size": 2,
				"outline_px": 1,
				"ease": "outExpo",
				"glow_k": 0.35,
				"ramp": ["#ffffff", "#c0cbdc", "#2ce8f5", "#0099db", "#124e89"],
				"envelope": {"start_s": 0.0, "appear_s": 0.04, "climax_s": 0.14, "sustain_s": 0.28, "dissipate_s": 0.54},
			},
			{
				"id": "frost_shards",
				"kind": "burst",
				"z_layer": "over",
				"count": 14,
				"radius_px": 14.0,
				"pixel_size": 2,
				"outline_px": 1,
				"speed_px_s": 72.0,
				"gravity_px_s2": 10.0,
				"ease": "outExpo",
				"glow_k": 0.35,
				"ramp": ["#ffffff", "#2ce8f5", "#0099db", "#124e89"],
				"envelope": {"start_s": 0.02, "appear_s": 0.06, "climax_s": 0.16, "sustain_s": 0.30, "dissipate_s": 0.50},
			},
		],
	},
	"melee_slash": {
		"schema": "vsvfx/1",
		"id": "melee_slash",
		"role": "melee_slash",
		"palette_id": "endesga32",
		"seed": 8002,
		"loop": false,
		"act": {
			"windup_s": 0.04,
			"release_s": 0.09,
			"recovery_s": 0.28,
			"hits": [
				{"t_s": 0.09, "tag": "slash_hit", "freeze_s": 0.05, "flash_s": 0.08, "flash_color": "#ffffff", "kick_px": 3.0, "kick_s": 0.14},
			],
		},
		"nodes": [
			{
				"id": "slash_arcs",
				"kind": "arc",
				"z_layer": "over",
				"count": 6,
				"radius_px": 16.0,
				"pixel_size": 2,
				"outline_px": 1,
				"ease": "outExpo",
				"fade_mode": "bayer4",
				"ramp": ["#ffffff", "#c0cbdc", "#8b9bb4", "#5a6988"],
				"envelope": {"start_s": 0.0, "appear_s": 0.03, "climax_s": 0.09, "sustain_s": 0.18, "dissipate_s": 0.36},
			},
			{
				"id": "slash_flash",
				"kind": "flash",
				"z_layer": "over",
				"count": 1,
				"radius_px": 6.0,
				"pixel_size": 1,
				"outline_px": 1,
				"ease": "outExpo",
				"fade_mode": "bayer4",
				"ramp": ["#ffffff", "#fee761", "#f77622"],
				"envelope": {"start_s": 0.02, "appear_s": 0.04, "climax_s": 0.09, "sustain_s": 0.14, "dissipate_s": 0.26},
			},
		],
	},
	"coin_pickup": {
		"schema": "vsvfx/1",
		"id": "coin_pickup",
		"role": "ui_feedback",
		"palette_id": "endesga32",
		"seed": 8003,
		"loop": false,
		"nodes": [
			{
				"id": "coin_flash",
				"kind": "flash",
				"z_layer": "over",
				"count": 1,
				"radius_px": 6.0,
				"pixel_size": 1,
				"outline_px": 1,
				"ease": "outBounce",
				"glow_k": 0.50,
				"ramp": ["#ffffff", "#fee761", "#feae34", "#d77643"],
				"envelope": {"start_s": 0.0, "appear_s": 0.04, "climax_s": 0.10, "sustain_s": 0.20, "dissipate_s": 0.38},
			},
			{
				"id": "coin_sparkles",
				"kind": "burst",
				"z_layer": "over",
				"count": 10,
				"radius_px": 14.0,
				"pixel_size": 1,
				"outline_px": 1,
				"speed_px_s": 62.0,
				"gravity_px_s2": -25.0,
				"ease": "outBounce",
				"glow_k": 0.45,
				"ramp": ["#ffffff", "#fee761", "#feae34", "#d77643"],
				"envelope": {"start_s": 0.0, "appear_s": 0.04, "climax_s": 0.12, "sustain_s": 0.24, "dissipate_s": 0.44},
			},
		],
	},
	"level_up_burst": {
		"schema": "vsvfx/1",
		"id": "level_up_burst",
		"role": "ui_feedback",
		"palette_id": "endesga32",
		"seed": 8004,
		"loop": false,
		"act": {
			"windup_s": 0.04,
			"release_s": 0.14,
			"recovery_s": 0.48,
			"hits": [
				{"t_s": 0.14, "tag": "chime_peak", "freeze_s": 0.03, "flash_s": 0.10, "flash_color": "#fee761", "kick_px": 2.0, "kick_s": 0.16},
			],
		},
		"nodes": [
			{
				"id": "lvl_ring",
				"kind": "ring",
				"z_layer": "ground",
				"count": 1,
				"radius_px": 17.0,
				"pixel_size": 2,
				"outline_px": 1,
				"ease": "outQuart",
				"glow_k": 0.55,
				"ramp": ["#ffffff", "#fee761", "#feae34", "#f77622"],
				"envelope": {"start_s": 0.0, "appear_s": 0.06, "climax_s": 0.18, "sustain_s": 0.36, "dissipate_s": 0.62},
			},
			{
				"id": "lvl_stars",
				"kind": "burst",
				"z_layer": "over",
				"count": 14,
				"radius_px": 14.0,
				"pixel_size": 2,
				"outline_px": 1,
				"speed_px_s": 54.0,
				"gravity_px_s2": -30.0,
				"ease": "outQuart",
				"glow_k": 0.50,
				"ramp": ["#ffffff", "#fee761", "#63c74d", "#2ce8f5"],
				"envelope": {"start_s": 0.02, "appear_s": 0.08, "climax_s": 0.22, "sustain_s": 0.40, "dissipate_s": 0.60},
			},
		],
	},
	"laser_beam": {
		"schema": "vsvfx/1",
		"id": "laser_beam",
		"role": "beam_pulse",
		"palette_id": "endesga32",
		"seed": 8005,
		"loop": false,
		"act": {
			"windup_s": 0.04,
			"release_s": 0.10,
			"recovery_s": 0.30,
			"hits": [
				{"t_s": 0.10, "tag": "beam_impact", "freeze_s": 0.04, "flash_s": 0.09, "flash_color": "#f6757a", "kick_px": 3.5, "kick_s": 0.16},
			],
		},
		"nodes": [
			{
				"id": "beam_flash",
				"kind": "flash",
				"z_layer": "over",
				"count": 1,
				"radius_px": 8.0,
				"pixel_size": 2,
				"outline_px": 1,
				"ease": "outExpo",
				"glow_k": 0.70,
				"ramp": ["#ffffff", "#f6757a", "#e43b44", "#a22633"],
				"envelope": {"start_s": 0.0, "appear_s": 0.03, "climax_s": 0.10, "sustain_s": 0.20, "dissipate_s": 0.36},
			},
			{
				"id": "beam_trail",
				"kind": "trail",
				"z_layer": "over",
				"count": 12,
				"radius_px": 16.0,
				"pixel_size": 2,
				"outline_px": 1,
				"ease": "outExpo",
				"glow_k": 0.65,
				"ramp": ["#ffffff", "#f6757a", "#e43b44", "#ff0044"],
				"envelope": {"start_s": 0.0, "appear_s": 0.04, "climax_s": 0.12, "sustain_s": 0.24, "dissipate_s": 0.40},
			},
		],
	},
	"shield_break": {
		"schema": "vsvfx/1",
		"id": "shield_break",
		"role": "hit_spark",
		"palette_id": "endesga32",
		"seed": 8006,
		"loop": false,
		"act": {
			"windup_s": 0.03,
			"release_s": 0.08,
			"recovery_s": 0.42,
			"hits": [
				{"t_s": 0.08, "tag": "shatter", "freeze_s": 0.06, "flash_s": 0.10, "flash_color": "#2ce8f5", "kick_px": 4.0, "kick_s": 0.18},
			],
		},
		"nodes": [
			{
				"id": "shield_ring",
				"kind": "ring",
				"z_layer": "ground",
				"count": 1,
				"radius_px": 16.0,
				"pixel_size": 2,
				"outline_px": 1,
				"ease": "outQuart",
				"glow_k": 0.45,
				"ramp": ["#ffffff", "#2ce8f5", "#0099db", "#124e89"],
				"envelope": {"start_s": 0.0, "appear_s": 0.03, "climax_s": 0.10, "sustain_s": 0.24, "dissipate_s": 0.48},
			},
			{
				"id": "shield_shards",
				"kind": "debris",
				"z_layer": "over",
				"count": 12,
				"radius_px": 16.0,
				"pixel_size": 2,
				"outline_px": 1,
				"speed_px_s": 70.0,
				"gravity_px_s2": 95.0,
				"ease": "outQuart",
				"glow_k": 0.40,
				"ramp": ["#ffffff", "#c0cbdc", "#2ce8f5", "#0099db"],
				"envelope": {"start_s": 0.02, "appear_s": 0.06, "climax_s": 0.16, "sustain_s": 0.30, "dissipate_s": 0.50},
			},
		],
	},
	"blood_splat": {
		"schema": "vsvfx/1",
		"id": "blood_splat",
		"role": "debris_burst",
		"palette_id": "endesga32",
		"seed": 8007,
		"loop": false,
		"nodes": [
			{
				"id": "splat_drops",
				"kind": "debris",
				"z_layer": "over",
				"count": 14,
				"radius_px": 15.0,
				"pixel_size": 2,
				"outline_px": 1,
				"speed_px_s": 66.0,
				"gravity_px_s2": 120.0,
				"ease": "outQuad",
				"fade_mode": "shrink",
				"ramp": ["#f6757a", "#e43b44", "#a22633", "#733e39"],
				"envelope": {"start_s": 0.0, "appear_s": 0.03, "climax_s": 0.12, "sustain_s": 0.28, "dissipate_s": 0.48},
			},
			{
				"id": "splat_flash",
				"kind": "flash",
				"z_layer": "over",
				"count": 1,
				"radius_px": 5.0,
				"pixel_size": 1,
				"outline_px": 1,
				"ease": "outQuad",
				"fade_mode": "shrink",
				"ramp": ["#f6757a", "#e43b44", "#a22633"],
				"envelope": {"start_s": 0.0, "appear_s": 0.02, "climax_s": 0.06, "sustain_s": 0.12, "dissipate_s": 0.22},
			},
		],
	},
	"chain_lightning": {
		"schema": "vsvfx/1",
		"id": "chain_lightning",
		"role": "magic_burst",
		"palette_id": "cyber_neon",
		"seed": 8008,
		"loop": false,
		"act": {
			"windup_s": 0.03,
			"release_s": 0.08,
			"recovery_s": 0.36,
			"hits": [
				{"t_s": 0.08, "tag": "zap_1", "freeze_s": 0.03, "flash_s": 0.06, "flash_color": "#c7dbff", "kick_px": 2.0, "kick_s": 0.12},
				{"t_s": 0.22, "tag": "zap_2", "freeze_s": 0.03, "flash_s": 0.06, "flash_color": "#94c4db", "kick_px": 2.5, "kick_s": 0.14},
			],
		},
		"nodes": [
			{
				"id": "zap_arcs",
				"kind": "arc",
				"z_layer": "over",
				"count": 8,
				"radius_px": 17.0,
				"pixel_size": 1,
				"outline_px": 1,
				"ease": "outQuart",
				"glow_k": 0.65,
				"ramp": ["#c7dbff", "#9cb7e6", "#9183cf", "#7264ad"],
				"envelope": {"start_s": 0.0, "appear_s": 0.03, "climax_s": 0.12, "sustain_s": 0.26, "dissipate_s": 0.44},
			},
			{
				"id": "zap_sparks",
				"kind": "burst",
				"z_layer": "over",
				"count": 10,
				"radius_px": 14.0,
				"pixel_size": 1,
				"outline_px": 1,
				"speed_px_s": 60.0,
				"gravity_px_s2": 0.0,
				"ease": "outQuart",
				"glow_k": 0.60,
				"ramp": ["#c7dbff", "#94c4db", "#7a95cc"],
				"envelope": {"start_s": 0.02, "appear_s": 0.06, "climax_s": 0.14, "sustain_s": 0.28, "dissipate_s": 0.42},
			},
		],
	},
	"shadow_dash": {
		"schema": "vsvfx/1",
		"id": "shadow_dash",
		"role": "aura_ring",
		"palette_id": "cyber_neon",
		"seed": 8009,
		"loop": false,
		"nodes": [
			{
				"id": "dash_ring",
				"kind": "ring",
				"z_layer": "ground",
				"count": 1,
				"radius_px": 15.0,
				"pixel_size": 2,
				"outline_px": 1,
				"ease": "inBack",
				"fade_mode": "bayer4",
				"ramp": ["#9183cf", "#7264ad", "#564a8a", "#282245"],
				"envelope": {"start_s": 0.0, "appear_s": 0.04, "climax_s": 0.14, "sustain_s": 0.26, "dissipate_s": 0.42},
			},
			{
				"id": "dash_trail",
				"kind": "trail",
				"z_layer": "over",
				"count": 10,
				"radius_px": 14.0,
				"pixel_size": 2,
				"outline_px": 1,
				"ease": "inBack",
				"fade_mode": "bayer4",
				"ramp": ["#9183cf", "#7264ad", "#3d3466", "#171429"],
				"envelope": {"start_s": 0.02, "appear_s": 0.06, "climax_s": 0.16, "sustain_s": 0.28, "dissipate_s": 0.44},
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

	static func bayer4_keep(px: int, py: int, alpha: float) -> bool:
		var thr: float = (float(BAYER4[((py & 3) << 2) | (px & 3)]) + 0.5) / 16.0
		return alpha > thr

	static func fit_ramp(ramp: Array, n: int) -> Array[String]:
		var out: Array[String] = []
		var l_len: int = ramp.size()
		if n <= 0 or l_len == 0:
			return out
		if n == 1:
			out.append(String(ramp[0]))
			return out
		if l_len == 1:
			var only_c: String = String(ramp[0])
			for _i in range(n):
				out.append(only_c)
			return out
		for i in range(n):
			if i == 0:
				out.append(String(ramp[0]))
			elif i == n - 1:
				out.append(String(ramp[l_len - 1]))
			else:
				var idx: int = (i * (l_len - 1) * 2 + (n - 1)) / (2 * (n - 1))
				out.append(String(ramp[idx]))
		return out

	static func eval_ease(mode: String, t: float) -> float:
		if is_nan(t) or t <= 0.0:
			return 0.0
		if t >= 1.0:
			return 1.0
		if mode == "outQuad":
			var u: float = 1.0 - t
			return 1.0 - u * u
		if mode == "outQuart":
			var u: float = 1.0 - t
			return 1.0 - u * u * u * u
		if mode == "outExpo":
			return 1.0 - pow(2.0, -10.0 * t)
		if mode == "inBack":
			var c1: float = 1.70158
			var c3: float = c1 + 1.0
			return c3 * t * t * t - c1 * t * t
		if mode == "outBounce":
			var n1: float = 7.5625
			var d1: float = 2.75
			if t < 1.0 / d1:
				return n1 * t * t
			if t < 2.0 / d1:
				var u1: float = t - 1.5 / d1
				return n1 * u1 * u1 + 0.75
			if t < 2.5 / d1:
				var u2: float = t - 2.25 / d1
				return n1 * u2 * u2 + 0.9375
			var u3: float = t - 2.625 / d1
			return n1 * u3 * u3 + 0.984375
		return t

	static func cycle(t: float, period_s: float) -> float:
		if not is_finite(t) or not is_finite(period_s) or period_s <= 1e-6:
			return 0.0
		var u: float = t / period_s
		var r: float = u - floor(u)
		if r < 0.0 or r >= 1.0:
			return 0.0
		return r

	static func loop_noise(px: float, py: float, phase: float, seed_val: int = 0) -> float:
		var st: int = (seed_val ^ 0x517CC1B7) & 0xFFFFFFFF
		var r0: Dictionary = mulberry32_step(st)
		st = int(r0["state"])
		var v0: float = float(r0["unit"])
		var r1: Dictionary = mulberry32_step(st)
		st = int(r1["state"])
		var v1: float = float(r1["unit"])
		var r2: Dictionary = mulberry32_step(st)
		st = int(r2["state"])
		var v2: float = float(r2["unit"])
		var r3: Dictionary = mulberry32_step(st)
		st = int(r3["state"])
		var r4: Dictionary = mulberry32_step(st)
		st = int(r4["state"])
		var v4: float = float(r4["unit"])
		var r5: Dictionary = mulberry32_step(st)
		st = int(r5["state"])
		var v5: float = float(r5["unit"])
		var r6: Dictionary = mulberry32_step(st)
		st = int(r6["state"])
		var v6: float = float(r6["unit"])
		var _r7: Dictionary = mulberry32_step(st)
		var ang: float = TAU * cycle(phase, 1.0)
		var cx: float = cos(ang)
		var sy: float = sin(ang)
		var o1: float = sin(px * 0.37 + py * 0.29 + cx * (1.2 + v0) + sy * (1.2 + v1) + v2 * TAU)
		var o2: float = sin(
			px * 0.73
			- py * 0.61
			+ (2.0 * cx * cx - 1.0) * (1.5 + v4)
			+ (2.0 * cx * sy) * (1.5 + v5)
			+ v6 * TAU
		)
		return (2.0 * o1 + o2) / 3.0

	static func transform_local_xy(
		dx: float,
		dy: float,
		flip_x: bool,
		flip_y: bool,
		angle_rad: float,
	) -> Vector2:
		var fx: float = -dx if flip_x else dx
		var fy: float = -dy if flip_y else dy
		var ca: float = cos(angle_rad)
		var sa: float = sin(angle_rad)
		return Vector2(fx * ca - fy * sa, fx * sa + fy * ca)

	static func transform_local_angle(
		a: float,
		flip_x: bool,
		flip_y: bool,
		angle_rad: float,
	) -> float:
		var sx: float = -1.0 if flip_x else 1.0
		var sy: float = -1.0 if flip_y else 1.0
		return atan2(sy * sin(a), sx * cos(a)) + angle_rad


# ---------------------------------------------------------------------------
# Bit-exact 16-bit split `mulberry32` PRNG & v1.6.8 craft math wrappers
# ---------------------------------------------------------------------------


static func _mul32(a: int, b: int) -> int:
	return _Core.mul32(a, b)


static func mulberry32_step(state: int) -> Dictionary:
	return _Core.mulberry32_step(state)


static func bayer4_keep(px: int, py: int, alpha: float) -> bool:
	return _Core.bayer4_keep(px, py, alpha)


static func fit_ramp(ramp: Array, n: int) -> Array[String]:
	return _Core.fit_ramp(ramp, n)


static func eval_ease(mode: String, t: float) -> float:
	return _Core.eval_ease(mode, t)


static func cycle(t: float, period_s: float) -> float:
	return _Core.cycle(t, period_s)


static func loop_noise(px: float, py: float, phase: float, seed_val: int = 0) -> float:
	return _Core.loop_noise(px, py, phase, seed_val)


static func transform_local_xy(
	dx: float,
	dy: float,
	flip_x: bool = false,
	flip_y: bool = false,
	angle_rad: float = 0.0,
) -> Vector2:
	return _Core.transform_local_xy(dx, dy, flip_x, flip_y, angle_rad)


static func transform_local_angle(
	a: float,
	flip_x: bool = false,
	flip_y: bool = false,
	angle_rad: float = 0.0,
) -> float:
	return _Core.transform_local_angle(a, flip_x, flip_y, angle_rad)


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


static func _has_any_preset(pname: String) -> bool:
	return _BUILTIN_PRESETS.has(pname) or VFX_EXTENDED_PRESETS.has(pname)


static func _get_raw_preset(pname: String) -> Dictionary:
	if _BUILTIN_PRESETS.has(pname):
		return (_BUILTIN_PRESETS[pname] as Dictionary).duplicate(true)
	if VFX_EXTENDED_PRESETS.has(pname):
		return (VFX_EXTENDED_PRESETS[pname] as Dictionary).duplicate(true)
	return {}


static func get_preset_names() -> PackedStringArray:
	var out: PackedStringArray = PackedStringArray()
	for k in _BUILTIN_PRESETS.keys():
		out.append(String(k))
	return out


static func get_all_preset_names() -> PackedStringArray:
	var names: Array[String] = []
	for k in _BUILTIN_PRESETS.keys():
		names.append(String(k))
	for k in VFX_EXTENDED_PRESETS.keys():
		names.append(String(k))
	names.sort()
	var out: PackedStringArray = PackedStringArray()
	for nm in names:
		out.append(nm)
	return out


static func get_preset(preset_name: String) -> Dictionary:
	var key: String = preset_name.strip_edges()
	return _get_raw_preset(key)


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
	if not (parent_raw is String) or not _has_any_preset(String(parent_raw)):
		return {
			"ok": false,
			"merged": {},
			"error": "Unknown extends preset '%s'" % str(parent_raw),
		}
	var parent_name: String = String(parent_raw)
	var merged: Dictionary = _get_raw_preset(parent_name)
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
	# When child specifies extends + valid ramp_preset without explicit palette_id/palette_colors,
	# clear inherited palette_id so the requested ramp_preset renders true-hue.
	var raw_child_rp: Variant = spec.get("ramp_preset", null)
	var has_child_rp: bool = (raw_child_rp is String) and VFX_RAMPS.has(String(raw_child_rp).strip_edges().to_lower())
	var has_child_palette: bool = spec.has("palette_id") or spec.has("palette_colors")
	if has_child_rp and not has_child_palette:
		merged["palette_id"] = null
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
			"visual_duration_s": 0.0,
			"total_duration_s": 0.0,
			"duration_s": 0.0,
			"max_duration_s": MAX_DURATION_S,
			"uses_light": false,
			"uses_shockwave": false,
			"vram_bytes": 0,
			"extra_dc": 0,
		},
	}


static func _stable_sort_hits(hits: Array) -> Array:
	# Insertion sort preserves input order on equal t_s across all GDScript engines.
	var out: Array = hits.duplicate()
	for i in range(1, out.size()):
		var cur: Dictionary = out[i]
		var cur_t: float = float(cur.get("t_s", 0.0))
		var j: int = i - 1
		while j >= 0 and float((out[j] as Dictionary).get("t_s", 0.0)) > cur_t:
			out[j + 1] = out[j]
			j -= 1
		out[j + 1] = cur
	return out


static func validate_and_compile(spec_or_preset: Variant) -> Dictionary:
	var errors: Array = []
	var warnings: Array = []
	var schema_notes: Array = []
	var degraded: bool = false

	var spec: Dictionary = {}
	if spec_or_preset is String:
		var pname: String = (spec_or_preset as String).strip_edges()
		if not _has_any_preset(pname):
			errors.append("Unknown VFX preset '%s'" % pname)
			return {"ok": false, "compiled": {}, "report": _empty_report(errors, warnings, false, schema_notes)}
		spec = _get_raw_preset(pname)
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
	var inherited_nodes: bool = spec.has("extends") and spec["extends"] != null and not spec.has("nodes")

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

	# Root-level v1.6.8 craft fields
	var loop_flag: bool = false
	if merged.has("loop") and merged["loop"] != null:
		if not (merged["loop"] is bool):
			errors.append("loop must be a bool")
		else:
			loop_flag = bool(merged["loop"])

	var fade_out_s: float = 0.25
	if merged.has("fade_out_s") and merged["fade_out_s"] != null:
		if not _is_finite_num(merged["fade_out_s"]):
			errors.append("fade_out_s must be a finite number")
		else:
			var f_v: float = float(merged["fade_out_s"])
			if f_v < 0.0 or f_v > MAX_FADE_OUT_S:
				fade_out_s = clampf(f_v, 0.0, MAX_FADE_OUT_S)
				degraded = true
				schema_notes.append("Clamped fade_out_s from %s to %s (range [0, %s])" % [str(f_v), str(fade_out_s), str(MAX_FADE_OUT_S)])
			else:
				fade_out_s = f_v

	var root_rp_key: String = ""
	if merged.has("ramp_preset") and merged["ramp_preset"] != null:
		if not (merged["ramp_preset"] is String):
			degraded = true
			schema_notes.append("Unknown ramp_preset '%s'; ignored" % str(merged["ramp_preset"]))
		else:
			var cand_rp: String = String(merged["ramp_preset"]).strip_edges().to_lower()
			if not cand_rp.is_empty():
				if VFX_RAMPS.has(cand_rp):
					root_rp_key = cand_rp
				else:
					degraded = true
					schema_notes.append("Unknown ramp_preset '%s'; ignored" % String(merged["ramp_preset"]))

	var root_fade_mode: String = "alpha"
	if merged.has("fade_mode") and merged["fade_mode"] != null:
		if merged["fade_mode"] is String and VFX_FADE_MODES.has(String(merged["fade_mode"])):
			root_fade_mode = String(merged["fade_mode"])
		else:
			degraded = true
			schema_notes.append("Unknown fade_mode '%s'; defaulted to 'alpha'" % str(merged["fade_mode"]))

	var root_ease: String = "linear"
	if merged.has("ease") and merged["ease"] != null:
		if merged["ease"] is String and VFX_EASE_MODES.has(String(merged["ease"])):
			root_ease = String(merged["ease"])
		else:
			degraded = true
			schema_notes.append("Unknown ease '%s'; defaulted to 'linear'" % str(merged["ease"]))

	var root_glow_k: float = 0.0
	if merged.has("glow_k") and merged["glow_k"] != null:
		if not _is_finite_num(merged["glow_k"]):
			errors.append("glow_k must be a finite number")
		else:
			var g_v: float = float(merged["glow_k"])
			if g_v < 0.0 or g_v > MAX_GLOW_K:
				root_glow_k = clampf(g_v, 0.0, MAX_GLOW_K)
				degraded = true
				schema_notes.append("Clamped glow_k from %s to %s (range [0, %s])" % [str(g_v), str(root_glow_k), str(MAX_GLOW_K)])
			else:
				root_glow_k = g_v

	var root_flip_x: bool = false
	if merged.has("flip_x") and merged["flip_x"] != null:
		if not (merged["flip_x"] is bool):
			errors.append("flip_x must be a bool")
		else:
			root_flip_x = bool(merged["flip_x"])

	var root_flip_y: bool = false
	if merged.has("flip_y") and merged["flip_y"] != null:
		if not (merged["flip_y"] is bool):
			errors.append("flip_y must be a bool")
		else:
			root_flip_y = bool(merged["flip_y"])

	var root_angle_deg: float = 0.0
	if merged.has("angle_deg") and merged["angle_deg"] != null:
		if not _is_finite_num(merged["angle_deg"]):
			errors.append("angle_deg must be a finite number")
		else:
			root_angle_deg = float(merged["angle_deg"])

	# game_feel validation
	var gf_out: Dictionary = {
		"hit_flash_s": 0.0,
		"hit_flash_color": DEFAULT_HIT_FLASH_HEX,
		"hit_flash_rgb": Color.from_string(DEFAULT_HIT_FLASH_HEX, Color(1.0, 0.97, 0.90, 1.0)),
		"hitstop_s": 0.0,
		"camera_kick_px": 0.0,
		"camera_kick_s": 0.0,
	}
	var has_explicit_gf: bool = merged.has("game_feel") and merged["game_feel"] != null
	if has_explicit_gf:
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

		# Ramp validation + 5-level extends/ramp_preset precedence + Oklab palette lock
		var has_existing_ramp: bool = false
		var existing_ramp_norm: Array[String] = []
		if node.has("ramp") and node["ramp"] != null:
			if not (node["ramp"] is Array) or (node["ramp"] as Array).is_empty():
				errors.append("%s.ramp must be a non-empty Array of hex colors" % prefix)
				continue
			var r_arr: Array = node["ramp"]
			var bad_hex: bool = false
			for ci in range(r_arr.size()):
				var pc: Dictionary = _parse_hex_color(r_arr[ci])
				if not bool(pc["ok"]):
					errors.append("%s.ramp[%d] invalid hex color '%s'" % [prefix, ci, str(r_arr[ci])])
					bad_hex = true
					break
				existing_ramp_norm.append(String(pc["hex"]))
			if bad_hex:
				continue
			has_existing_ramp = true

		var node_rp_key: String = ""
		if node.has("ramp_preset") and node["ramp_preset"] != null:
			if not (node["ramp_preset"] is String):
				degraded = true
				schema_notes.append("Unknown %s.ramp_preset '%s'; ignored" % [prefix, str(node["ramp_preset"])])
			else:
				var cand_nrp: String = String(node["ramp_preset"]).strip_edges().to_lower()
				if not cand_nrp.is_empty():
					if VFX_RAMPS.has(cand_nrp):
						node_rp_key = cand_nrp
					else:
						degraded = true
						schema_notes.append("Unknown %s.ramp_preset '%s'; ignored" % [prefix, String(node["ramp_preset"])])

		var ramp_hex: Array[String] = []
		if not node_rp_key.is_empty():
			var src_rp: Array = VFX_RAMPS[node_rp_key] as Array
			var target_len: int = clampi(existing_ramp_norm.size(), 2, MAX_RAMP_STOPS) if has_existing_ramp else src_rp.size()
			ramp_hex = _Core.fit_ramp(src_rp, target_len)
		elif (not inherited_nodes) and has_existing_ramp:
			ramp_hex = existing_ramp_norm.duplicate()
		elif not root_rp_key.is_empty():
			var src_rp2: Array = VFX_RAMPS[root_rp_key] as Array
			var target_len2: int = clampi(existing_ramp_norm.size(), 2, MAX_RAMP_STOPS) if has_existing_ramp else src_rp2.size()
			ramp_hex = _Core.fit_ramp(src_rp2, target_len2)
		elif has_existing_ramp:
			ramp_hex = existing_ramp_norm.duplicate()
		else:
			ramp_hex = ["#ffffff", "#c0cbdc"]
			warnings.append("%s.ramp omitted; defaulted to ['#ffffff', '#c0cbdc']" % prefix)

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

		# Node-level craft fields (inherit root defaults when omitted)
		var n_fade_mode: String = root_fade_mode
		if node.has("fade_mode") and node["fade_mode"] != null:
			if node["fade_mode"] is String and VFX_FADE_MODES.has(String(node["fade_mode"])):
				n_fade_mode = String(node["fade_mode"])
			else:
				degraded = true
				schema_notes.append("Unknown %s.fade_mode '%s'; defaulted to '%s'" % [prefix, str(node["fade_mode"]), root_fade_mode])

		var n_ease: String = root_ease
		if node.has("ease") and node["ease"] != null:
			if node["ease"] is String and VFX_EASE_MODES.has(String(node["ease"])):
				n_ease = String(node["ease"])
			else:
				degraded = true
				schema_notes.append("Unknown %s.ease '%s'; defaulted to '%s'" % [prefix, str(node["ease"]), root_ease])

		var n_glow_k: float = root_glow_k
		if node.has("glow_k") and node["glow_k"] != null:
			if not _is_finite_num(node["glow_k"]):
				errors.append("%s.glow_k must be a finite number" % prefix)
				continue
			var ng_v: float = float(node["glow_k"])
			if ng_v < 0.0 or ng_v > MAX_GLOW_K:
				n_glow_k = clampf(ng_v, 0.0, MAX_GLOW_K)
				degraded = true
				schema_notes.append("Clamped %s.glow_k from %s to %s (range [0, %s])" % [prefix, str(ng_v), str(n_glow_k), str(MAX_GLOW_K)])
			else:
				n_glow_k = ng_v

		var n_flip_x: bool = root_flip_x
		if node.has("flip_x") and node["flip_x"] != null:
			if not (node["flip_x"] is bool):
				errors.append("%s.flip_x must be a bool" % prefix)
				continue
			n_flip_x = bool(node["flip_x"])

		var n_flip_y: bool = root_flip_y
		if node.has("flip_y") and node["flip_y"] != null:
			if not (node["flip_y"] is bool):
				errors.append("%s.flip_y must be a bool" % prefix)
				continue
			n_flip_y = bool(node["flip_y"])

		var n_angle_deg: float = root_angle_deg
		if node.has("angle_deg") and node["angle_deg"] != null:
			if not _is_finite_num(node["angle_deg"]):
				errors.append("%s.angle_deg must be a finite number" % prefix)
				continue
			n_angle_deg = float(node["angle_deg"])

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
			"fade_mode": n_fade_mode,
			"glow_k": n_glow_k,
			"ease": n_ease,
			"flip_x": n_flip_x,
			"flip_y": n_flip_y,
			"angle_deg": n_angle_deg,
			"ramp": snapped_hex,
			"ramp_colors": snapped_colors,
			"ramp_original": ramp_orig,
			"envelope": envelope,
		}
		if not node_rp_key.is_empty():
			entry["ramp_preset"] = node_rp_key
		elif not root_rp_key.is_empty() and (inherited_nodes or not has_existing_ramp):
			entry["ramp_preset"] = root_rp_key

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

	var nodes_duration_s: float = _compute_total_duration(compiled_nodes)

	# Validate loop_period_s
	var loop_period_s: float = 0.0
	var lp_raw: Variant = merged.get("loop_period_s", null)
	if loop_flag:
		if lp_raw != null:
			if not _is_finite_num(lp_raw) or float(lp_raw) <= 0.0:
				errors.append("loop_period_s must be a positive finite number (got '%s')" % str(lp_raw))
			else:
				var lpv: float = float(lp_raw)
				if lpv < MIN_LOOP_PERIOD_S:
					loop_period_s = MIN_LOOP_PERIOD_S
					degraded = true
					schema_notes.append("Clamped loop_period_s from %ss to %ss" % [str(lpv), str(MIN_LOOP_PERIOD_S)])
				elif lpv > MAX_DURATION_S:
					loop_period_s = MAX_DURATION_S
					degraded = true
					schema_notes.append("Clamped loop_period_s from %ss to %ss" % [str(lpv), str(MAX_DURATION_S)])
				else:
					loop_period_s = lpv
		else:
			if nodes_duration_s <= 0.0:
				errors.append("loop: true requires loop_period_s > 0 or positive node duration")
			else:
				var lpv2: float = nodes_duration_s
				if lpv2 < MIN_LOOP_PERIOD_S:
					loop_period_s = MIN_LOOP_PERIOD_S
					degraded = true
					schema_notes.append("Clamped loop_period_s from %ss to %ss" % [str(lpv2), str(MIN_LOOP_PERIOD_S)])
				elif lpv2 > MAX_DURATION_S:
					loop_period_s = MAX_DURATION_S
					degraded = true
					schema_notes.append("Clamped loop_period_s from %ss to %ss" % [str(lpv2), str(MAX_DURATION_S)])
				else:
					loop_period_s = lpv2
	elif lp_raw != null and _is_finite_num(lp_raw) and float(lp_raw) > 0.0:
		loop_period_s = clampf(float(lp_raw), MIN_LOOP_PERIOD_S, MAX_DURATION_S)

	# Validate act choreography (hard-rejected with loop: true)
	var compiled_act: Variant = null
	var act_raw: Variant = merged.get("act", null)
	var max_hit_t: float = 0.0
	if act_raw != null:
		if loop_flag:
			errors.append("loop: true cannot be combined with non-null act")
		elif not (act_raw is Dictionary):
			errors.append("act must be a Dictionary or null")
		else:
			var act_d: Dictionary = act_raw
			var phase_vals: Dictionary = {"windup_s": 0.0, "release_s": 0.0, "recovery_s": 0.0}
			for pk in ["windup_s", "release_s", "recovery_s"]:
				var pv: Variant = act_d.get(pk, 0.0)
				if pv == null:
					pv = 0.0
				if not _is_finite_num(pv) or float(pv) < 0.0:
					errors.append("act.%s must be a non-negative finite number (got '%s')" % [pk, str(pv)])
					phase_vals[pk] = 0.0
				else:
					phase_vals[pk] = float(pv)
			if float(phase_vals["release_s"]) < float(phase_vals["windup_s"]):
				errors.append("act.release_s (%s) < act.windup_s (%s)" % [str(phase_vals["release_s"]), str(phase_vals["windup_s"])])
			if float(phase_vals["release_s"]) + float(phase_vals["recovery_s"]) > MAX_DURATION_S:
				errors.append("act.release_s + act.recovery_s exceeds max_duration_s=%s" % str(MAX_DURATION_S))

			var compiled_hits: Array = []
			var hits_raw: Variant = act_d.get("hits", [])
			if hits_raw == null:
				hits_raw = []
			if not (hits_raw is Array):
				errors.append("act.hits must be an Array")
			elif (hits_raw as Array).size() > MAX_ACT_HITS:
				errors.append("act.hits count %d exceeds MAX_ACT_HITS=%d" % [(hits_raw as Array).size(), MAX_ACT_HITS])
			else:
				var h_arr: Array = hits_raw
				for hi in range(h_arr.size()):
					var hp: String = "act.hits[%d]" % hi
					if not (h_arr[hi] is Dictionary):
						errors.append("%s must be a Dictionary" % hp)
						continue
					var h_item: Dictionary = h_arr[hi]
					var ht_raw: Variant = h_item.get("t_s", null)
					if not _is_finite_num(ht_raw):
						errors.append("%s.t_s must be a finite number" % hp)
						continue
					var ht: float = float(ht_raw)
					if ht < 0.0 or ht > MAX_DURATION_S:
						errors.append("%s.t_s (%s) out of range [0, %s]" % [hp, str(ht), str(MAX_DURATION_S)])
						continue
					var h_tag: String = String(h_item.get("tag", "hit_%d" % hi)).strip_edges()
					if h_tag.is_empty():
						h_tag = "hit_%d" % hi
					var h_feel: Dictionary = {
						"freeze_s": 0.0,
						"flash_s": 0.0,
						"flash_color": DEFAULT_HIT_FLASH_HEX,
						"flash_rgb": Color.from_string(DEFAULT_HIT_FLASH_HEX, Color(1.0, 0.97, 0.90, 1.0)),
						"kick_px": 0.0,
						"kick_s": 0.0,
					}
					var hcaps: Array = [
						["freeze_s", MAX_HITSTOP_S],
						["flash_s", MAX_HIT_FLASH_S],
						["kick_px", MAX_CAMERA_KICK_PX],
						["kick_s", MAX_CAMERA_KICK_S],
					]
					for pair in hcaps:
						var fk: String = String(pair[0])
						var fmax: float = float(pair[1])
						if not h_item.has(fk) or h_item[fk] == null:
							continue
						if not _is_finite_num(h_item[fk]):
							errors.append("%s.%s must be a finite number" % [hp, fk])
							continue
						var fv: float = float(h_item[fk])
						if fv < 0.0 or fv > fmax:
							var cl_fv: float = clampf(fv, 0.0, fmax)
							h_feel[fk] = cl_fv
							degraded = true
							schema_notes.append("Clamped %s.%s from %s to %s (range [0, %s])" % [hp, fk, str(fv), str(cl_fv), str(fmax)])
						else:
							h_feel[fk] = fv
					if float(h_feel["kick_px"]) > 0.0 and (not h_item.has("kick_s") or h_item["kick_s"] == null):
						h_feel["kick_s"] = 0.16
					if h_item.has("flash_color") and h_item["flash_color"] != null:
						var pfc: Dictionary = _parse_hex_color(h_item["flash_color"])
						if not bool(pfc["ok"]):
							errors.append("Invalid %s.flash_color '%s'" % [hp, str(h_item["flash_color"])])
						else:
							h_feel["flash_color"] = String(pfc["hex"])
							h_feel["flash_rgb"] = pfc["color"] as Color
					compiled_hits.append({
						"t_s": ht,
						"tag": h_tag,
						"freeze_s": h_feel["freeze_s"],
						"flash_s": h_feel["flash_s"],
						"flash_color": h_feel["flash_color"],
						"flash_rgb": h_feel["flash_rgb"],
						"kick_px": h_feel["kick_px"],
						"kick_s": h_feel["kick_s"],
					})
					if ht > max_hit_t:
						max_hit_t = ht
				compiled_hits = _stable_sort_hits(compiled_hits)

			compiled_act = {
				"windup_s": float(phase_vals["windup_s"]),
				"release_s": float(phase_vals["release_s"]),
				"recovery_s": float(phase_vals["recovery_s"]),
				"hits": compiled_hits,
			}
			if (
				has_explicit_gf
				and not compiled_hits.is_empty()
				and (float(gf_out["hit_flash_s"]) > 0.0 or float(gf_out["hitstop_s"]) > 0.0 or float(gf_out["camera_kick_px"]) > 0.0)
			):
				warnings.append("Both root game_feel and non-empty act.hits are specified; act.hits supersedes root game_feel at runtime")
			if max_hit_t > nodes_duration_s:
				warnings.append("act hit at %ss extends past visual duration %ss" % [str(max_hit_t), str(nodes_duration_s)])

	if not errors.is_empty():
		return {"ok": false, "compiled": {}, "report": _empty_report(errors, warnings, degraded, schema_notes)}

	var visual_duration_s: float = loop_period_s if loop_flag else nodes_duration_s
	var duration_s: float = maxf(nodes_duration_s, max_hit_t) if compiled_act != null else visual_duration_s
	var budget: Dictionary = {
		"node_count": compiled_nodes.size(),
		"max_nodes": MAX_NODES,
		"max_specks_per_node": MAX_SPECKS_PER_NODE,
		"peak_specks": peak_specks,
		"total_peak_specks": peak_specks,
		"max_total_peak_specks": MAX_TOTAL_PEAK_SPECKS,
		"visual_duration_s": visual_duration_s,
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
		"loop": loop_flag,
		"loop_period_s": loop_period_s,
		"fade_out_s": fade_out_s,
		"fade_mode": root_fade_mode,
		"glow_k": root_glow_k,
		"ease": root_ease,
		"flip_x": root_flip_x,
		"flip_y": root_flip_y,
		"angle_deg": root_angle_deg,
		"game_feel": gf_out,
		"act": compiled_act,
		"nodes": compiled_nodes,
		"budget": budget.duplicate(true),
	}
	if not root_rp_key.is_empty():
		compiled["ramp_preset"] = root_rp_key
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
	var _loop: bool = false
	var _loop_period: float = 0.0
	var _fade_out_s: float = 0.25
	var _stopping: bool = false
	var _stop_elapsed: float = 0.0
	var _prev_cycle_idx: int = 0
	var _act: Variant = null
	var _act_hits: Array = []
	var _fired_act_hits: Dictionary = {}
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

		_loop = bool(_compiled.get("loop", false))
		_loop_period = float(_compiled.get("loop_period_s", 0.0))
		if _loop and (not is_finite(_loop_period) or _loop_period <= 1e-6):
			_loop_period = maxf(MIN_LOOP_PERIOD_S, _duration)
		var raw_fo: float = float(_compiled.get("fade_out_s", 0.25))
		_fade_out_s = clampf(raw_fo if is_finite(raw_fo) else 0.25, 0.0, MAX_FADE_OUT_S)

		_act = _compiled.get("act", null)
		if _act is Dictionary:
			var h_v: Variant = (_act as Dictionary).get("hits", [])
			if h_v is Array:
				_act_hits = h_v as Array
		# Non-empty act.hits strictly supersedes root game_feel
		if not _act_hits.is_empty():
			_game_feel_fired = true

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
			var flip_x: bool = bool(node.get("flip_x", false))
			var flip_y: bool = bool(node.get("flip_y", false))
			var angle_rad: float = deg_to_rad(float(node.get("angle_deg", 0.0)))
			var det: float = (-1.0 if flip_x else 1.0) * (-1.0 if flip_y else 1.0)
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
				var u_p: float = 0.0
				if _loop:
					var r4: Dictionary = _Core.mulberry32_step(st)
					st = int(r4["state"])
					u_p = float(r4["unit"])
				var base_ang: float = ((u0 - 0.5) * spread_rad) if use_cone else (u0 * TAU)
				var ang: float = _Core.transform_local_angle(base_ang, flip_x, flip_y, angle_rad) + _yaw_rad
				var spd_mul: float = 0.35 + 0.80 * u1
				var jit: float = (u2 - 0.5) * 5.0 * det
				var rad_mul: float = u2
				if kind == "smoke":
					spd_mul = 0.6 + 0.6 * u1
				specs.append({
					"ang": ang,
					"spd_mul": spd_mul,
					"col_jit": u2 * 0.25,
					"fade_roll": u3,
					"u_p": u_p,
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
		var stop_alpha: float = 1.0
		if _stopping:
			if _fade_out_s <= 0.0:
				return
			stop_alpha = clampf(1.0 - (_stop_elapsed / _fade_out_s), 0.0, 1.0)
			if stop_alpha <= 0.001:
				return
		var eval_t: float = (_Core.cycle(_elapsed, _loop_period) * _loop_period) if _loop else _elapsed
		var base_seed: int = int(_compiled.get("seed", 0)) & 0xFFFFFFFF

		for ni in range(_nodes.size()):
			var node: Dictionary = _nodes[ni]
			var kind: String = String(node.get("kind", ""))
			if kind == "light_pulse" or kind == "decal_scorch":
				continue

			var env: Dictionary = node["envelope"]
			var start_s: float = float(env["start_s"])
			var dissipate_s: float = float(env["dissipate_s"])
			var node_span: float = maxf(1e-6, dissipate_s - start_s)
			var is_particle: bool = _SPECK_KINDS.has(kind)

			var prog: float = 0.0
			var alpha: float = 1.0
			var sc: float = 1.0
			if _loop and is_particle:
				prog = 0.0
				alpha = stop_alpha
				sc = 1.0
			elif _loop and not is_particle:
				var phase: float = _Core.cycle(eval_t, _loop_period)
				var s_wave: float = sin(TAU * phase)
				var c_wave: float = 0.5 - 0.5 * cos(TAU * phase)
				if kind == "ring" or kind == "shockwave":
					alpha = (0.70 + 0.30 * c_wave) * stop_alpha
					sc = 1.0
					prog = c_wave
				else:
					alpha = (0.72 + 0.28 * s_wave) * stop_alpha
					sc = 0.90 + 0.15 * s_wave
					prog = c_wave
				if alpha <= 0.01:
					continue
			else:
				var ev: Dictionary = _Core.eval_envelope(env, eval_t)
				if not bool(ev["active"]) or float(ev["alpha"]) <= 0.01:
					continue
				prog = float(ev["progress"])
				alpha = clampf(float(ev["alpha"]) * stop_alpha, 0.0, 1.0)
				sc = float(ev["scale"])
				if alpha <= 0.01:
					continue

			var fade_mode: String = String(node.get("fade_mode", "alpha"))
			var glow_k: float = float(node.get("glow_k", 0.0))
			var ease_mode: String = String(node.get("ease", "linear"))
			var ease_prog: float = _Core.eval_ease(ease_mode, prog)
			var flip_x: bool = bool(node.get("flip_x", false))
			var flip_y: bool = bool(node.get("flip_y", false))
			var angle_rad: float = deg_to_rad(float(node.get("angle_deg", 0.0)))
			var det: float = (-1.0 if flip_x else 1.0) * (-1.0 if flip_y else 1.0)

			var z_layer: String = String(node.get("z_layer", "over"))
			var target: Array[Dictionary] = _ground_prims if z_layer == "ground" else _over_prims
			var base_origin: Vector2 = _ground_origin if z_layer == "ground" else _origin
			var offset_xy: Vector2 = node.get("offset_xy", Vector2.ZERO) if node.get("offset_xy") is Vector2 else Vector2.ZERO
			var off_t: Vector2 = _Core.transform_local_xy(offset_xy.x, offset_xy.y, flip_x, flip_y, angle_rad)
			var ncx: float = base_origin.x + off_t.x
			var ncy: float = base_origin.y + off_t.y
			var radius: float = float(node.get("radius_px", 12.0))
			var ps: int = maxi(1, int(node.get("pixel_size", 1)))
			var outline_px: int = maxi(0, int(node.get("outline_px", 0)))
			var outline_col: Color = DEFAULT_INK_OUTLINE if outline_px > 0 else Color(0.0, 0.0, 0.0, 0.0)
			var col: Color = _sample_ramp(node, prog)
			var dt_local: float = maxf(0.0, eval_t - start_s)
			var pspecs: Array = _particle_seeds[ni] if ni < _particle_seeds.size() else []

			if kind == "flash":
				var r: int = 0
				var out_a: float = alpha
				if fade_mode == "shrink":
					var r_f: float = radius * sc * alpha
					if r_f < 0.5:
						continue
					r = maxi(1, int(floor(r_f + 0.5)))
					out_a = 1.0
				else:
					r = maxi(1, roundi(radius * sc * maxf(0.25, alpha)))
				target.append({
					"kind": "flash",
					"x": roundi(ncx),
					"y": roundi(ncy),
					"size": maxi(1, ps),
					"radius": r,
					"angle": _yaw_rad + angle_rad,
					"spread": 0.0,
					"color": col,
					"outline": outline_col,
					"alpha": out_a,
					"fade_mode": fade_mode,
					"glow_k": glow_k,
					"speck_index": 0,
				})
			elif kind == "ring" or kind == "shockwave":
				var cur_r: int = (
					maxi(2, roundi(radius * (0.75 + 0.25 * prog)))
					if _loop
					else maxi(2, roundi(radius * maxf(0.05, 0.20 + 0.80 * ease_prog)))
				)
				var sz_r: int = maxi(1, ps)
				var out_a_r: float = alpha
				if fade_mode == "shrink":
					if float(sz_r) * alpha < 0.5:
						continue
					sz_r = maxi(1, int(floor(float(sz_r) * alpha + 0.5)))
					out_a_r = 1.0
				target.append({
					"kind": kind,
					"x": roundi(ncx),
					"y": roundi(ncy),
					"size": sz_r,
					"radius": cur_r,
					"angle": _yaw_rad + angle_rad,
					"spread": 0.0,
					"color": col,
					"outline": outline_col,
					"alpha": out_a_r,
					"fade_mode": fade_mode,
					"glow_k": glow_k,
					"speck_index": 0,
				})
			elif kind == "arc":
				var spread_rad: float = deg_to_rad(float(node.get("spread_deg", 360.0))) * det
				var n_arcs: int = pspecs.size()
				for pi in range(n_arcs):
					var ps_d: Dictionary = pspecs[pi]
					var p_alpha: float = alpha
					var p_prog: float = prog
					var p_ease: float = ease_prog
					if _loop:
						var phase_off: float = (float(pi) + float(ps_d["u_p"])) / float(maxi(1, n_arcs))
						var p_phase: float = _Core.cycle(eval_t / _loop_period + phase_off, 1.0)
						var ev_p: Dictionary = _Core.eval_envelope(env, start_s + p_phase * node_span)
						p_alpha = clampf(float(ev_p["alpha"]) * stop_alpha, 0.0, 1.0)
						if p_alpha <= 0.01:
							continue
						p_prog = p_phase
						p_ease = _Core.eval_ease(ease_mode, p_prog)
					var sz_a: int = ps
					var out_a_a: float = p_alpha
					if fade_mode == "shrink":
						if float(sz_a) * p_alpha < 0.5:
							continue
						sz_a = maxi(1, int(floor(float(sz_a) * p_alpha + 0.5)))
						out_a_a = 1.0
					var ang: float = float(ps_d["ang"])
					var seg_len: float = maxf(2.0, radius * maxf(0.05, 0.35 + 0.65 * p_ease))
					var acol: Color = _sample_ramp(node, clampf(p_prog * 0.4 + float(ps_d["col_jit"]) * 2.4, 0.0, 1.0))
					target.append({
						"kind": "arc",
						"x": roundi(ncx + cos(ang) * seg_len * 0.5),
						"y": roundi(ncy + sin(ang) * seg_len * 0.5),
						"size": sz_a,
						"radius": maxi(2, roundi(seg_len)),
						"angle": ang,
						"spread": spread_rad,
						"color": acol,
						"outline": outline_col,
						"alpha": out_a_a,
						"fade_mode": fade_mode,
						"glow_k": glow_k,
						"speck_index": pi,
					})
			else:
				# burst, smoke, debris, trail
				var speed: float = float(node.get("speed_px_s", 55.0)) * 0.35
				var grav: float = float(node.get("gravity_px_s2", 40.0 if kind == "debris" else 0.0)) * 0.25
				var rise: float = float(node.get("rise_px_s", 22.0 if kind == "smoke" else 0.0)) * 0.45
				var spread_deg: float = float(node.get("spread_deg", 360.0))
				var n_pts: int = pspecs.size()
				for pi in range(n_pts):
					var ps_d: Dictionary = pspecs[pi]
					var p_alpha: float = alpha
					var p_sc: float = sc
					var p_prog: float = prog
					var p_ease: float = ease_prog
					var dt_p: float = dt_local
					if _loop:
						var phase_off: float = (float(pi) + float(ps_d["u_p"])) / float(maxi(1, n_pts))
						var p_phase: float = _Core.cycle(eval_t / _loop_period + phase_off, 1.0)
						var ev_p: Dictionary = _Core.eval_envelope(env, start_s + p_phase * node_span)
						p_alpha = clampf(float(ev_p["alpha"]) * stop_alpha, 0.0, 1.0)
						if p_alpha <= 0.01:
							continue
						p_sc = float(ev_p["scale"])
						p_prog = p_phase
						p_ease = _Core.eval_ease(ease_mode, p_prog)
						dt_p = p_phase * node_span
					if fade_mode == "alpha" and p_alpha < 0.30 and float(ps_d["fade_roll"]) > p_alpha * 2.5:
						continue
					var dt_travel: float = p_ease * node_span
					var ang: float = float(ps_d["ang"])
					var spd: float = speed * float(ps_d["spd_mul"])
					var pcol: Color = _sample_ramp(node, clampf(p_prog * 0.8 + float(ps_d["col_jit"]), 0.0, 1.0))
					var px: float = ncx
					var py: float = ncy
					var sz: int = ps
					if kind == "smoke":
						var rad0: float = float(ps_d["rad_mul"]) * minf(radius * 0.45, 9.0)
						var noise_dx: float = _Core.loop_noise(float(pi), float(ni), p_prog, base_seed + pi) * 1.5 if _loop else 0.0
						px = ncx + cos(ang) * (rad0 + maxf(0.0, p_ease) * 5.0) + noise_dx
						py = ncy + sin(ang) * (rad0 * 0.5) - dt_p * rise * float(ps_d["spd_mul"])
						sz = maxi(1, roundi(float(ps) * (0.7 + 0.7 * p_sc)))
					elif kind == "trail":
						px = ncx + cos(ang) * minf(radius, 18.0) * p_ease
						py = ncy + sin(ang) * minf(radius, 18.0) * p_ease
					else:
						px = ncx + cos(ang) * spd * dt_travel
						py = ncy + sin(ang) * spd * dt_travel + 0.5 * grav * dt_p * dt_p
					var out_a_p: float = p_alpha
					if fade_mode == "shrink":
						if float(sz) * p_alpha < 0.5:
							continue
						sz = maxi(1, int(floor(float(sz) * p_alpha + 0.5)))
						out_a_p = 1.0
					target.append({
						"kind": kind,
						"x": roundi(px),
						"y": roundi(py),
						"size": sz,
						"radius": sz,
						"angle": ang,
						"spread": deg_to_rad(spread_deg) * det,
						"color": pcol,
						"outline": outline_col,
						"alpha": out_a_p,
						"fade_mode": fade_mode,
						"glow_k": glow_k,
						"speck_index": pi,
					})

	func pop_due_events(t_now: float = -1.0) -> Array[Dictionary]:
		var out: Array[Dictionary] = []
		var t_check: float = _elapsed if (t_now < 0.0 or not is_finite(t_now)) else maxf(0.0, t_now)
		# Do NOT short-circuit on _finished so terminal-step act_hit events drain cleanly.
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

		if not _loop and not _stopping and not _act_hits.is_empty():
			for hi in range(_act_hits.size()):
				if _fired_act_hits.has(hi):
					continue
				var h: Dictionary = _act_hits[hi]
				var ht: float = float(h.get("t_s", 0.0))
				if ht <= t_check + 1e-6:
					_fired_act_hits[hi] = true
					var fc: Color = (
						h.get("flash_rgb", Color(1.0, 0.97, 0.90, 1.0))
						if h.get("flash_rgb") is Color
						else Color.from_string(DEFAULT_HIT_FLASH_HEX, Color(1.0, 0.97, 0.90, 1.0))
					)
					out.append({
						"kind": "act_hit",
						"hit_index": hi,
						"tag": String(h.get("tag", "hit_%d" % hi)),
						"t": ht,
						"hit_flash_s": float(h.get("flash_s", 0.0)),
						"hit_flash_color": fc,
						"hitstop_s": float(h.get("freeze_s", 0.0)),
						"camera_kick_px": float(h.get("kick_px", 0.0)),
						"camera_kick_s": float(h.get("kick_s", 0.0)),
					})

		var t_node_check: float = (_Core.cycle(t_check, _loop_period) * _loop_period) if _loop else t_check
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
			if start_s <= t_node_check + 1e-6:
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

	func stop(custom_fade_out_s: float = -1.0) -> void:
		if _finished:
			return
		var eff_fade: float = (
			_fade_out_s
			if (custom_fade_out_s < 0.0 or not is_finite(custom_fade_out_s))
			else clampf(custom_fade_out_s, 0.0, MAX_FADE_OUT_S)
		)
		_fade_out_s = eff_fade
		if eff_fade <= 0.0:
			_finished = true
			_stopping = false
			_ground_prims.clear()
			_over_prims.clear()
			return
		if not _stopping:
			_stopping = true
			_stop_elapsed = 0.0
		_rebuild_primitives()

	func step(dt: float) -> void:
		if _finished:
			return
		if not is_finite(dt) or dt <= 0.0:
			return
		var safe_dt: float = minf(dt, MAX_DURATION_S + 1.0)
		_elapsed += safe_dt
		if _stopping:
			_stop_elapsed += safe_dt
			if _stop_elapsed >= _fade_out_s - 1e-9:
				_finished = true
				_ground_prims.clear()
				_over_prims.clear()
				return
		if _loop:
			var cyc_idx: int = int(floor(_elapsed / maxf(1e-6, _loop_period)))
			if cyc_idx > _prev_cycle_idx:
				_prev_cycle_idx = cyc_idx
				for ni in range(_nodes.size()):
					var nd: Dictionary = _nodes[ni]
					if String(nd.get("kind", "")) == "light_pulse":
						_fired_nodes.erase(String(nd.get("id", "node_%d" % ni)))
			_rebuild_primitives()
			return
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

	func is_looping() -> bool:
		return _loop

	func is_stopping() -> bool:
		return _stopping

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


# ---- v1.7.0 C2: Opt-in Tactical Wave Bridge (`vswave/1` — distinct from `vsvfx/1`) ----

static func build_sonic_wave_spec(
	origin_xy: Vector2,
	dir_xy: Vector2,
	speed_vox_s: float = 140.0,
	max_range_vox: float = 180.0,
	half_width_vox: float = 14.0,
	refract_amp_vox: float = 5.0,
	color: Color = Color(0.55, 0.92, 1.0),
) -> Dictionary:
	var d_safe: Vector2 = dir_xy
	if not is_finite(d_safe.x) or not is_finite(d_safe.y) or d_safe.length_squared() <= 1e-8:
		d_safe = Vector2(1.0, 0.0)
	else:
		d_safe = d_safe.normalized()
	return {
		"schema": "vswave/1",
		"kind": "sonic_refract",
		"origin_xy": origin_xy,
		"dir_xy": d_safe,
		"speed_vox_s": maxf(1.0, speed_vox_s if is_finite(speed_vox_s) else 140.0),
		"max_range_vox": maxf(1.0, max_range_vox if is_finite(max_range_vox) else 180.0),
		"half_width_vox": maxf(2.0, half_width_vox if is_finite(half_width_vox) else 14.0),
		"refract_amp_vox": maxf(0.0, refract_amp_vox if is_finite(refract_amp_vox) else 5.0),
		"color": color,
	}


static func build_laser_beam_spec(
	p0_xy: Vector2,
	p1_xy: Vector2,
	duration_s: float = 0.35,
	core_w: float = 1.8,
	halo_w: float = 5.5,
	color: Color = Color(1.0, 0.22, 0.18),
) -> Dictionary:
	var eff_core: float = maxf(0.25, core_w if is_finite(core_w) else 1.8)
	var eff_halo: float = maxf(eff_core + 0.5, halo_w if is_finite(halo_w) else 5.5)
	return {
		"schema": "vswave/1",
		"kind": "laser_beam",
		"p0_xy": p0_xy,
		"p1_xy": p1_xy,
		"duration_s": maxf(0.01, duration_s if is_finite(duration_s) else 0.35),
		"core_w": eff_core,
		"halo_w": eff_halo,
		"color": color,
	}


static func spawn_tactical_wave_on_terrain(terrain: Node2D, wave_spec: Dictionary) -> String:
	if terrain == null or not is_instance_valid(terrain):
		return ""
	if str(wave_spec.get("schema", "")) != "vswave/1":
		return ""
	var kind: String = str(wave_spec.get("kind", ""))
	if kind == "sonic_refract":
		if not terrain.has_method("trigger_sonic_wave"):
			return ""
		var orig_v: Variant = wave_spec.get("origin_xy", Vector2.ZERO)
		var dir_v: Variant = wave_spec.get("dir_xy", Vector2(1.0, 0.0))
		if not (orig_v is Vector2) or not (dir_v is Vector2):
			return ""
		var col_v: Variant = wave_spec.get("color", Color(0.55, 0.92, 1.0))
		var col: Color = (col_v as Color) if col_v is Color else Color(0.55, 0.92, 1.0)
		return str(terrain.call(
			"trigger_sonic_wave",
			orig_v as Vector2,
			dir_v as Vector2,
			float(wave_spec.get("speed_vox_s", 140.0)),
			float(wave_spec.get("max_range_vox", 180.0)),
			float(wave_spec.get("half_width_vox", 14.0)),
			float(wave_spec.get("refract_amp_vox", 5.0)),
			col
		))
	elif kind == "laser_beam":
		if not terrain.has_method("trigger_laser_beam"):
			return ""
		var p0_v: Variant = wave_spec.get("p0_xy", Vector2.ZERO)
		var p1_v: Variant = wave_spec.get("p1_xy", Vector2.ZERO)
		if not (p0_v is Vector2) or not (p1_v is Vector2):
			return ""
		var col_v: Variant = wave_spec.get("color", Color(1.0, 0.22, 0.18))
		var col: Color = (col_v as Color) if col_v is Color else Color(1.0, 0.22, 0.18)
		return str(terrain.call(
			"trigger_laser_beam",
			p0_v as Vector2,
			p1_v as Vector2,
			float(wave_spec.get("duration_s", 0.35)),
			float(wave_spec.get("core_w", 1.8)),
			float(wave_spec.get("halo_w", 5.5)),
			col
		))
	return ""
