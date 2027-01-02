# `vst2d/1` Schema, Exporters & Clean-Room Godot 4.4 Snippet

See [SKILL.md](../SKILL.md) for the Dual-Context table and 4 footgun guards, and the 3 focused API cards ([terrain_canvas2d_api.md](./terrain_canvas2d_api.md), [sprite_stack_and_batch_api.md](./sprite_stack_and_batch_api.md), [presenter_and_template2d.md](./presenter_and_template2d.md)) for full GDScript signatures.

---

## 1. `vst2d/1` JSON Scene State Schema

Exported by `VoxelTerrainCanvas2D.export_scene_state_dict()` and `cli.py export-terrain-2d`. Hard size cap: **`262,144` bytes** (`MAX_STATE_JSON_BYTES`). All numbers must be finite (`NaN`/`Infinity` rejected).

```json
{
  "schema": "vst2d/1",
  "map_path": "rts_template/maps/skirmish_valley.vsmap.json",
  "biome": "temperate",
  "camera": {
    "center_vs": [0.0, 0.0],
    "yaw_deg": 0.0,
    "pitch_deg": 42.8,
    "pixel_scale": 2.0
  },
  "voxel": {
    "snap_xy": 2.0,
    "step_z": 1.5
  },
  "lighting": {
    "sun_az_deg": 315.0,
    "sun_elev_deg": 56.5,
    "shadow_strength": 0.56,
    "shading_bands": 5,
    "hue_shift_strength": 0.34,
    "animate_water": true,
    "vpl_light_steps": 0
  },
  "occlusion": {
    "enabled": true,
    "alpha": 0.28
  },
  "craters": [
    { "xy": [12.0, -8.0], "radius_vox": 10.0, "depth_vox": 6.0, "rim_vox": 1.5 }
  ],
  "units": [
    { "name": "tank_01", "world_xy": [0.0, 0.0], "unit_height_vox": 12.0 }
  ],
  "point_lights": [
    { "pos_vs": [12.0, -8.0, 8.0], "radius_vox": 48.0, "color": [1.0, 0.6, 0.2], "intensity": 1.8 }
  ],
  "searchlights": [
    {
      "id": "tower_0",
      "origin_vox": [0.0, 0.0, 18.0],
      "target_xy": [48.0, 12.0],
      "cone_rad": 0.35,
      "range_vox": 160.0,
      "color": [1.0, 0.96, 0.78],
      "intensity": 1.25,
      "behavior_mode": 1,
      "sweep_amp_rad": 0.45,
      "sweep_speed": 1.1,
      "orbit_radius_vox": 0.0,
      "phase": 0.0
    }
  ],
  "tactical": {
    "fow_enabled": true,
    "rings": [
      { "pos_xy": [0.0, 0.0], "radius_vox": 24.0, "width_vox": 1.5, "color": [0.25, 0.92, 0.45, 0.85], "dashed": false }
    ]
  }
}
```

### Field Constraints & Omission Rules

- `biome`: one of `temperate`, `desert`, `arctic`, `archipelago`, `urban_ruins`.
- `camera`: `pitch_deg` in `[15.0..80.0]`, `pixel_scale` in `[1.0..8.0]`.
- `craters` (max `64`): `xy` finite `[x, y]` in `[-8192..8192]`, `radius_vox` in `(0..512]`, `depth_vox` in `[0..256]`, `rim_vox` in `[0..64]`.
- `units` (max `128`): `name` matches `^[A-Za-z0-9_-]{1,64}$`, `world_xy` finite `[x, y]` in `[-8192..8192]`, `unit_height_vox` finite number.
- `point_lights` *(optional — **omitted** by `export_scene_state_dict()` when empty)*: max `16`, `pos_vs` `[x, y, z]` (`xy` in `[-8192..8192]`, `z` in `[-512..512]`), `radius_vox` in `(0..512]`, `color` RGB in `[0..1]`, `intensity` in `[0..4]`.
- `lighting.vpl_light_steps` *(optional — **omitted** when `0`)*: `int` in `[0..32]` (`0` = disabled, `>= 2` enables chroma-preserving stepped lighting and bypasses `shading_bands` Bayer dither).
- `searchlights` *(optional — **omitted** when empty)*: max `4`, validated identically by Godot `VoxelTerrainCanvas2D.gd`, Python `engine/tileset_exporter.py` (`validate_vst2d_searchlights()`), and `POST /api/v2/maps/export-canvas2d`. Keys: `id` (`^[A-Za-z0-9_-]{1,64}$`), `origin_vox` (`[x,y,z]`), `target_xy` (`[x,y]`), `cone_rad` (`[0.02..1.35]`), `range_vox` (`(0..512]`), `color` (`RGB` in `[0..1]`), `intensity` (`[0..4]`), `behavior_mode` (`0=static`, `1=sweep`, `2=circle`, `3=follow`), `sweep_amp_rad` (`[0..pi]`), `sweep_speed` (`[-16..16]`), `orbit_radius_vox`, `phase`.
- `tactical` *(optional — **omitted** by `export_scene_state_dict()` when `fow_enabled == false` and `rings` is empty)*: `fow_enabled` (`bool`), `rings` (max `16`, `pos_xy` in `[-8192..8192]`, `radius_vox` in `(0..512]`, `width_vox` in `(0..32]`, `color` RGB or RGBA in `[0..1]`, `dashed` `bool`).
- `water` *(optional — **omitted** when defaults)*: 9 validated keys (`enhanced`, `layers_mask`, `quantize_levels`, `caustics_strength`, `ripple_strength`, `shore_foam_rings`, `bed_refraction_strength`, `wave_amp`, `trail_budget`).
- `foliage` *(optional — **omitted** when defaults)*: 7 validated keys (`grass_enhanced`, `grass_density`, `grass_blade_height_px`, `grass_bend_gain`, `wind_vec_xy`, `wind_gust_strength`, `wind_gust_freq`).
- `map_path`: rejects null bytes, backslashes, and `..` traversal.

---

## 2. Exact `cli.py` Export & SDK Commands (Studio Repo Only)

All flags below match `cli.py` verbatim. Do not expect `cli.py` inside an exported Godot game repo.

### `install-sdk`
Copies Path B into `--out`, Path A 2D scripts (`SpriteStack2D.gd`, `SpriteStackBatch2D.gd`, `SpriteStackAngleCache2D.gd`, `VoxelTerrainCanvas2D.gd`, shaders) into sibling `sprite_stack_2d/`, and optionally templates into the parent game root.

```bash
python3 cli.py install-sdk --out ../my_game/addons/voxel_path_b --with-2d-template [--with-template] [--clean]
```

### `export-tileset` (Track A)
Bakes a voxel biome tileset (`wang16` or `blob47`) + Godot 4.4 `TileSet` `.tres` + companion maps.

```bash
python3 cli.py export-tileset --biome temperate --out exports/tiles_temp [--mode wang16|blob47] [--tile-vox 16] [--floors 2] [--elev-deg 42.8] [--angles 1|4] [--maps normal,depth,ao] [--seed 42] [--godot-res-dir res://tiles] [--name my_tiles]
```

`--biome` choices: `archipelago`, `arctic`, `desert`, `temperate`, `urban_ruins`. `--tile-vox`: `8..32`. `--floors`: `1..3`.

### `export-map-2d` (Track A)
Converts a `.vsmap.json` map into a Godot 4.4 stacked `TileMapLayer` `.tscn` + matching voxel tileset.

```bash
python3 cli.py export-map-2d map.vsmap.json --out exports/map_2d [--mode wang16|blob47] [--tile-vox 16] [--floors 2] [--elev-deg 42.8] [--seed 42] [--godot-res-dir res://map_2d]
```

### `export-terrain-2d` (Track B)
Exports a `.vsmap.json` map into a portable Godot 4.4 `VoxelTerrainCanvas2D` bundle (`*.vsmap.json`, `vst2d/1` state JSON, `.tscn`, preview PNG, manifest, and optional `scripts/` copy).

```bash
python3 cli.py export-terrain-2d map.vsmap.json --out exports/terrain_2d [--yaw-deg 0] [--pitch-deg 42.8] [--pixel-scale 2] [--state-json preset.vst2d.json] [--godot-res-dir res://terrain_2d] [--scripts-res-dir res://] [--no-bundle-scripts]
```

### Companion Asset Exporters (Path A, `2x HD` Spritesheets & `PixelPresenter2D`)

```bash
python3 cli.py export-path-a grizzly_v2.vsvox --out exports/unit_path_a [--scale 1.0] [--scale2x-sizes 1.5,2] [--hd-subpixel-2x] [--asset-id unit_id] [--no-dedup]
python3 cli.py export-spritesheet grizzly_v2.vsvox --out exports/unit_sheet [--dirs 16] [--shadow projected|oval|none] [--outline 0|1|2] [--maps normal,emissive,depth] [--hd-subpixel-2x] [--godot-res-dir res://sheets] [--asset-id unit_id]
python3 cli.py export-single-html grizzly_v2.vsvox --out exports/unit_viewer.html [--mode webgl2|canvas2d] [--view-mode final|sprite_stack|normals|volume_ao|wipe] [--presenter nearest|sharp_bilinear|integer|crt_subtle]
```

---

## 3. REST API Equivalents (`server_routers/maps_roster.py`)

| Method & Path | Key Inputs | Returns |
| :--- | :--- | :--- |
| `POST /api/v2/maps/export-2d` | `map` (or `map_path`), `mode` (`wang16`/`blob47`), `tile_vox` (`8..32`), `floors` (`1..3`), `elev_deg` (`15..90`), `seed`, `godot_res_dir` | `{ok, zip_filename, zip_url, preview_png_b64, layer_counts, metadata}` |
| `POST /api/v2/maps/export-canvas2d` | `map` (or `map_path`), `state` (optional `vst2d/1` dict/JSON string, validates `point_lights` & `tactical`), `bundle_scripts` (`bool`, default `true`), `godot_res_dir`, `scripts_res_dir` | `{ok, zip_filename, zip_url, preview_png_b64, state_json, metadata}` |
| `GET /api/v2/maps/load` | Query `map_path` (`.json`, validated `vsmap/1`, rejects traversal & oversize with `413`) | `{ok, map_path, vsmap}` |
| `GET /api/v2/maps/props` | None | `{props: [{id, label, source, unit_height_vox, has_path_a}, ...]}` |

---

## 4. Minimal Exported-Project Godot 4.4 Snippet (Clean-Room)

Attach to a `Node2D` inside a Godot 4.4 project created with `install-sdk --with-2d-template`. Uses zero SDK `class_name` type annotations and respects all 4 footgun guards:

```gdscript
extends Node2D

var _terrain: Node2D = null
var _batch: Node2D = null
var _unit: Node2D = null
var _unit_pos := Vector3(0.0, 0.0, 0.0)

static func _resolve_sdk_2d_dir() -> String:
	for cand in ["res://addons/sprite_stack_2d", "res://sprite_stack_2d", "res://"]:
		var probe: String = cand.path_join("VoxelTerrainCanvas2D.gd")
		if ResourceLoader.exists(probe) or FileAccess.file_exists(probe):
			return cand
	return "res://"

func _ready() -> void:
	var sdk_dir: String = _resolve_sdk_2d_dir()
	var terrain_script: Script = load(sdk_dir.path_join("VoxelTerrainCanvas2D.gd")) as Script
	var batch_script: Script = load(sdk_dir.path_join("SpriteStackBatch2D.gd")) as Script
	var stack_script: Script = load(sdk_dir.path_join("SpriteStack2D.gd")) as Script

	_terrain = terrain_script.new() as Node2D
	_terrain.z_index = -2
	add_child(_terrain)
	_terrain.load_vsmap("res://rts_template/maps/skirmish_valley.vsmap.json")
	_terrain.use_height_pyramid = true
	_terrain.set_fow_enabled(true)

	_batch = batch_script.new() as Node2D
	_batch.set("y_band_height", 48)
	_batch.set("outline_mode", 1)
	add_child(_batch)

	_unit = stack_script.new() as Node2D
	_unit.set("render_mode", 1) # SINGLE_QUAD_FAST
	_unit.set("use_shared_outline_batch", true)
	_unit.load_manifest("res://template_2d/assets/grizzly_v2/metadata.json")
	var root_id: String = _unit.get_root_part_id()
	if not root_id.is_empty():
		_unit.set_part_angle_deg(root_id, 45.0)
	add_child(_unit)

	_unit_pos.z = _terrain.sample_height(_unit_pos.x, _unit_pos.y)
	_terrain.reveal_fow_circle(Vector2(_unit_pos.x, _unit_pos.y), 140.0)
	_terrain.stamp_tread_mark(Vector2(_unit_pos.x, _unit_pos.y), 3.0, 0.75)
	_terrain.set_tactical_rings([{
		"pos_xy": Vector2(_unit_pos.x, _unit_pos.y),
		"radius_vox": 20.0,
		"width_vox": 1.5,
		"color": Color(0.25, 0.92, 0.45, 0.85),
		"dashed": false,
	}])
	_terrain.set_point_lights([{
		"pos_vs": _unit_pos + Vector3(0.0, 0.0, 12.0),
		"radius_vox": 64.0,
		"color": Color(1.0, 0.72, 0.32),
		"intensity": 1.4,
	}])
	_terrain.flush_tactical_textures()
	_terrain.sync_batch_2d(_batch, [{"node": _unit, "world_pos": _unit_pos, "unit_height_vox": 12.0}])
```
