# `vsply/1` Declarative 2D-to-3D Slice DSL Reference

Source of truth: `engine/ply_dsl.py` (`PLY_SCHEMA = "vsply/1"`, zero `eval`).
Compiles layered ASCII slice stacks into the exact same `CompiledCsgPart` bundle structure as `engine/csg_voxel.py`.

```bash
python3 cli.py build-ply <spec.json> --out <dir> [--asset-id <id>] [--preset armor] [--drop-floating] [--json]
python3 cli.py doc-route ply --schema-json
```

REST: `POST /api/v2/ply/build`.

## 1. Root & Part Fields

Root fields:
- `schema`: `"vsply/1"` (required)
- `asset_id`: safe ID matching `^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$`
- `canonical_dz`: finite float in `(0, 16.0]` (default `1.0`)
- `voxel_size`: optional finite float in `(0, 16.0]`
- `default_elev_deg`: float (default `42.8`)
- `solid_interior`: bool (default `true`)
- `interior_color`: optional `#rrggbb` fill color for enclosed slice pockets
- `palette`: optional array of `#rrggbb` hex strings
- `legend`: map of single character glyph -> `null | #rrggbb | [r,g,b] | {color, material_id, team, emissive, tag}`
- `parts[]`: non-empty array; at least one root part with `parent_id: null`
- `sockets[]`: optional array (supports `anchor_pin` referencing parent part's `anchor_pins`)

Part fields (`parts[]`):
- `id`: unique safe ID
- `parent_id`: parent part `id` or `null`
- `attach_xyz`: `[x, y, z]` local offset (added on top of `attach_pin` when both are set)
- `attach_mode`: `"free"` or `"roof_locked"`
- `attach_pin`: key in parent part's `anchor_pins` (emits `UNKNOWN_ANCHOR_PIN` if missing)
- `anchor_pins`: `{"pin_name": [x, y] or [x, y, z]}` (2-tuples default Z to top of part `occ.shape[0] - piv_z`)
- `pivot_xyz`: `[x, y, z]`
- `base_yaw_deg`: float
- `z_base`: initial Z cursor offset
- `solid_interior`: bool (inherits root `solid_interior`)
- `interior_color`: optional `#rrggbb` override
- `legend`: per-part legend overrides merged on top of root `legend`
- `caster_layer_default`: `0` (ground) or `1` (elevated/aircraft)
- `motion`, `recoil`: forwarded to `CompiledCsgPart`
- `layers[]` (alias `ops[]`): non-empty array of `vsply/1` slice ops

## 2. Default Glyph Legend (`DEFAULT_PLY_LEGEND`)

| Glyph | Meaning | Color | `material_id` | Mask |
| --- | --- | --- | --- | --- |
| `.` or ` ` | Empty / air | `null` | — | — |
| `#` | Concrete / Stone | `#6e7681` | `6` | — |
| `A` | Matte Armor | `#7b8794` | `0` | — |
| `M` | Brushed Metal | `#9ca3af` | `2` | — |
| `D` | Rubber / Dark | `#1f2937` | `5` | — |
| `G` | Glass / Canopy | `#38bdf8` | `4` | — |
| `W` | Wood / Crate | `#a16207` | `9` | — |
| `T` | Team Painted Steel | `#4b8df8` | `1` | `team: 1.0` |
| `E` | Energy / Emissive | `#38e8ff` | `15` | `emissive: 1.0` |
| `H` | Hazard / Plastic | `#eab308` | `14` | — |

Any unmapped glyph encountered in `ascii_grid` emits `UNKNOWN_GLYPH`.

## 3. Slice Operations (`VALID_PLY_OPS`)

| `op` (alias `type`) | Parameters | Behavior |
| --- | --- | --- |
| `ascii_grid` | `grid[]`, `mirror_x?`, `mirror_xy?`, `mirror_center?`, `offset_xy?`, `z_start?`/`z?`, `extrude?`/`height?`/`repeat?`, `taper?`, `chamfer?`, `solid_interior?` | Rasterizes 2D glyph rows, expands mirrors, fills enclosed interior, stamps upward from `z_cursor` |
| `extrude` | Source: `grid[]` OR `rect: [x0,y0,x1,y1]` OR `copy_prev: true`; `height`/`extrude` (default `1`), `z_start?`/`z?`, `taper?`, `chamfer?`, `color?`, `team?`, `emissive?`, `material_id?`, `offset_xy?` | Extrudes a grid, filled rectangle, or previous top slice |
| `taper` | `grid[]?`, `height`/`extrude` (`2`), `inset`/`taper` (`1`), `z_start?`/`z?`, `mirror_x?`, `mirror_xy?`, `mirror_center?`, `offset_xy?` | Applies 4-neighbor progressive XY erosion upward across extruded slices (or tail slices when no `grid`) |
| `chamfer` | `grid[]?`, `height`/`extrude` (`2`), `steps`/`chamfer` (`1`), `z_start?`/`z?`, `mirror_x?`, `mirror_xy?`, `mirror_center?`, `offset_xy?` | Applies 8-neighbor corner/edge erosion on the top slice (`k == h - 1`) |
| `loft` | `grid_a[]` (alias `from`), `grid_b[]` (alias `to`), `z_height`/`height`/`extrude` (`>= 1`, default `2`), `mirror_x?`, `mirror_xy?`, `mirror_center?`, `offset_xy?`, `solid_interior?` | 2D signed-distance morph (chamfer distance pure NumPy) interpolating `grid_a` to `grid_b` over `z_height` slices |
| `cut` | Shape: `grid[]` OR `rect: [x0,y0,x1,y1]` OR `box: [x0,y0,z0,x1,y1,z1]`; `z_range?`, `all_z?`, `offset_xy?` | Subtracts voxels from existing slices inside target Z range |
| `engrave` | Shape: `grid[]` OR `rect: [x0,y0,x1,y1]` OR `box: [x0,y0,z0,x1,y1,z1]`; `z_range?`, `depth?` (default `1`), `color?`, `material_id?`, `emissive?`, `offset_xy?` | Carves surface relief and optionally recolors rim and floor (`z - 1`) voxels |

## 4. Solid Interior, Bounds & Guards

1. **`solid_interior` Fill:** `_fill_solid_interior_2d()` runs a deterministic 4-connected border flood-fill over air pixels and fills strictly enclosed air pockets with `interior_color` (or mean slice RGB if unset), keeping `mat_id >= 0` (defaults to `0`).
2. **`thin_runs >= 2x2` Guard:** `_detect_thin_runs_2d()` checks every occupied voxel in every slice for membership in at least one `2x2` occupied block. Any thin pixel emits a `THIN_RUN` warning with `count`.
3. **Zero `eval` & Strict Bounds:**
   - `PLY_MAX_COORD = 512.0`
   - `PLY_MAX_EXTENT = 256.0`
   - `PLY_MAX_HEIGHT = 256.0`
   - `PLY_MAX_AXIS_VOXELS = 256`
   - `PLY_MAX_VOXEL_SIZE = 16.0`
   - Safe ID regex (`^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$`), rejecting `..`, `/`, `\`, `:`, and NUL.
4. **26-Connected Component Guard:** Multiple disconnected islands emit `FLOATING_COMPONENT` (or are pruned when compiled with `--drop-floating`).
5. **Validation & Runtime Diagnostic Codes:**
   - Errors: `INVALID_ROOT`, `INVALID_SCHEMA`, `UNSAFE_ID`, `EMPTY_PARTS`, `INVALID_PART`, `MISSING_PART_ID`, `DUPLICATE_PART_ID`, `EMPTY_LAYERS`, `INVALID_OP`, `UNKNOWN_OP`, `BOUNDS_EXCEEDED`, `INVALID_HEIGHT`, `MISSING_GRID`, `UNKNOWN_GLYPH`, `MISSING_LOFT_GRIDS`, `MISSING_EXTRUDE_SOURCE`, `MISSING_CUT_SHAPE`, `NO_ROOT`, `UNKNOWN_PARENT`, `PARENT_CYCLE`, `UNKNOWN_ANCHOR_PIN`, `INVALID_SOCKET`, `UNKNOWN_SOCKET_PARENT`.
   - Warnings: `NO_ADDITIVE_OPS`, `THIN_RUN`, `FLOATING_COMPONENT`, `FLOATING_PIVOT`, `GROUND_Z_DETACHED`, `SIBLING_REST_OVERLAP`.

See [SKILL.md](../SKILL.md) and [author_check_gates.md](./author_check_gates.md) for rig audits and repair hints.
