# VoxelStack Studio v1.4.0

A portable, zero-framework **Dual-Mode 2.5D Sprite-Stacking & True-Voxel RTS Engine Studio** (`Path A` PNG Sprite-Stacking + `Path B` `.vsvox` Hybrid GPU Impostor / 6-DOF 3D SDF Ray-Marching) with a **Drop-In, AI-Native Godot 4.3+ RD Compute SDK**, a **WebGL2 Reference Runtime**, **Z-Stacked Volumetric Character/Mech Animations (`VSVX v1 + TLV ANIM`)**, **2D Slice / Aseprite Live Import (`import-slices --watch`)**, and a **pure NumPy+Pillow Closed-Loop 360° Inverse Reconstruction Pipeline (`vscsg/1`)**.

Convert **4-view orthographic sprite sheets** (`TOP | SIDE | FRONT | BACK`), **2D Sprite-Stacking slice strips / Aseprite clip folders** (`import-slices`), **MagicaVoxel `.vox` files**, **Sculta 3D `.glb` bundles**, or a **single reference image** (`build-csg` / `refine-ref`) into classic sprite-stack atlases (`Path A`) or compact binary **`.vsvox` (`VSVX v1 + TLV`)** voxel volumes (`Path B`) with exact Chebyshev $L_\infty$ distance fields, `2×RGBA8` View-Relative Bucketed LRU Impostors (`32 / 64 / 96 / 128 / 192 / 256 px` with Atomic Super-Block Recycling), `6-DOF` articulated ray-marching, **`16×16` Shared-Memory Tile-Binned Shadows + Night-Safe & Hill-Locked Contact AO**, **`10-bit` fp16-safe (`1..1,023` units) Depth-Directed `EntityID` Outlines**, ground-plane texel-snapped camera presentation, **`8/9` upside-down animated water reflections**, **living battlefield GPU waves/craters/grass/particles/debris**, **Linear `Oklab ΔL=0` hue-shifted pixel-art lighting**, **4-stage volumetric damage**, **`9/9` Strategic Zoom Icon Melt**, **64-bit Lockstep Desync Hashing**, **`2×2` AI Diagnostic Sheet Capture**, and **5-pass Vulkan GPU timestamps**.

---

## Table of Contents

- [Dual-Mode Architecture Overview](#dual-mode-architecture-overview)
- [Release Milestones (`v1.0` → `v1.4.0`)](#release-milestones-v10--v140)
- [Quick Start](#quick-start)
- [Complete Feature Catalog & Examples](#complete-feature-catalog--examples)
  - [1. Classic 4-View Orthographic Baking (`Path A` + `Path B` Dual Export)](#1-classic-4-view-orthographic-baking-path-a--path-b-dual-export)
  - [2. MagicaVoxel `.vox` & Sculta 3D `.glb` Pipelines + `.vsvox.json` Manifest](#2-magicavoxel-vox--sculta-3d-glb-pipelines--vsvoxjson-manifest)
  - [3. Single-Image 360° Inverse Reconstruction (`vscsg/1`, `build-csg`, `refine-ref`)](#3-single-image-360-inverse-reconstruction-vscsg1-build-csg-refine-ref)
  - [4. Binary `.vsvox` v1 Codec, Exact Chebyshev $L_\infty$ DF, 16-Entry `MaterialLUT` & Z-Cutaway](#4-binary-vsvox-v1-codec-exact-chebyshev-l_infty-df-16-entry-materiallut--z-cutaway)
  - [5. Godot 4.3+ Drop-In AI-Native SDK (`install-sdk`, `VoxelViewportRig`, RD Compute)](#5-godot-43-drop-in-ai-native-sdk-install-sdk-voxelviewportrig-rd-compute)
  - [6. 6-DOF Articulated Physics, Closed-Form `ChassisSpringODE`, Recoil & 3D Sockets](#6-6-dof-articulated-physics-closed-form-chassisspringode-recoil--3d-sockets)
  - [7. HeightMap Terrain, Unified Shadows, Depth-Directed Outlines, Camera & RTS Picking](#7-heightmap-terrain-unified-shadows-depth-directed-outlines-camera--rts-picking)
  - [8. Strategic Zoom Icon Melt (`9/9` — Godot 4 & WebGL2)](#8-strategic-zoom-icon-melt-99--godot-4--webgl2)
  - [9. WebGL2 Path B Reference Runtime & FastAPI REST API](#9-webgl2-path-b-reference-runtime--fastapi-rest-api)
  - [10. Living Battlefield (`VoxelEnvironmentModule`, `8/9` Water Reflections, Waves, Grass, Particles & `6-DOF` Debris)](#10-living-battlefield-voxelenvironmentmodule-89-water-reflections-waves-grass-particles--6-dof-debris)
  - [11. Pixel-Art Craft (`Oklab ΔL=0` Lighting, `32` PointLights, Volumetric Damage & 5-Pass Vulkan GPU Profiling)](#11-pixel-art-craft-oklab-δl0-lighting-32-pointlights-volumetric-damage--5-pass-vulkan-gpu-profiling)
  - [12. Volumetric Animations, 2D Slice / Aseprite Bridge & `462`-Unit Swarm Scaling (`v1.4.0`)](#12-volumetric-animations-2d-slice--aseprite-bridge--462-unit-swarm-scaling-v140)
  - [13. Practical Per-Model Cookbook (Trooper, Mech Walker, Grizzly Tank, Assault Gunship, Power Factory 128 & WebGL2)](#13-practical-per-model-cookbook-trooper-mech-walker-grizzly-tank-assault-gunship-power-factory-128--webgl2)
- [Live Studio & Vulkan `v1.4.0` Visual Showcase](#live-studio--vulkan-v140-visual-showcase)
- [Verification & Automated Test Matrix](#verification--automated-test-matrix)
- [Directory Structure](#directory-structure)
- [Versioning Policy](#versioning-policy)

---

## Dual-Mode Architecture Overview

| Feature | **Path A — Sprite-Stacking** (`SpriteStack2D` / Canvas2D) | **Path B — `.vsvox` Hybrid Voxel Engine** (`Godot 4.3+ RD Compute` & `WebGL2`) |
| :--- | :--- | :--- |
| **Asset Format** | `metadata.json` v3.0 + `C·N·E·T` PNG slice atlases (also compiles straight into Path B via `import-slices`!) | Binary `.vsvox` **`VSVX v1 + TLV`** (`RG8/RGBA8` `Grid3D` + `SkinTable` + optional Z-stacked `"ANIM"` TLV chunk with `CHUNK_CRITICAL / ADVISORY`, **100% backward-compatible with `v1.0–v1.3.1`**) + `<asset>.vsvox.json` manifest |
| **Primary Runtime** | `runtime/sprite_stack_runtime.js`, `adapters/godot/SpriteStack2D.gd` | `adapters/godot/voxel_path_b/` (Drop-In SDK), `runtime/voxel_gl_runtime.js` (WebGL2) |
| **Rendering Architecture** | Stacked 2D slice layers + lazy angle cache | **Bucketed `2048²` LRU Impostor Atlas** (`32/64/96/128/192/256 px` tiers with **Atomic Super-Block Recycling** & **Age-Boosted Fanout**, `1` instanced draw/page, `18-bit` orthogonal `MODEL_MATRIX[2]` with `9-bit rel_yaw_384`) + **Strict Single-Axis 3D DDA + Exact $L_\infty$ Jump** (`1` instanced OBB draw/part type, `15-bit` `frame_idx6` in `INSTANCE_CUSTOM.w`) |
| **Articulation, Animation & Physics** | Z-yaw + pre-baked X/Y frames | Full **6-DOF Quaternion Hierarchy** (`hull -> turret -> gun`) + **Z-Stacked Volumetric `ANIM` Clips** (`<= 64` frames, `Hip Bobbing` attach deltas, sparse `socket_deltas`, `prewarm_clip()`, live `--watch` + `reload_vsvox_asset()`), Gate 4.1 recoil, **Closed-Form Exact `ChassisSpringODE`** (`20/60/144 Hz`), closed-loop rubber treads (`mat_id=5`), & `540°/s` rotor blur (`100% IMPOSTOR`) |
| **Living Battlefield (`v1.3.0+`)** | — | **`8/9` real upside-down animated water reflections** (`det=+1`, `0-Frame` lag), `1024² @ 1:1 RGBA8` toroidal treads/craters/grass-bend, `512² @ 2vox RG16F` Velocity-Verlet waves (`ALPHA=0.36`, Sponge Border), `O(1)` brick-staggered `8×8` clustered grass (`1 DC`), `2,048` `19-bit` GPU voxel particles (`1 DC`), `0.2 ms` GPU craters + river-breach passability, & `1/60 s` Lockstep `6-DOF` detached turrets (`VoxelDebrisRig`, ref-counted `wreck_mask` cover) |
| **Lighting, Shadows & Pixel Craft** | Directional projected ground shadow | **Linear `Oklab ΔL=0` Hue-Shifted Ramp** (`< 1e-4` parity across Godot 4, WebGL2 & Python), up to **`32` dynamic PointLights** (`0` extra DCs), **4-stage fragment volumetric damage** (`0%` LRU pollution), world/object-locked `bayer4x4` (**`0.05%` boiling**), **`16×16` Shared-Memory Tile-Binned Shadows + Night-Safe/Hill-Locked Contact AO**, & **0-Frame HDR `10-bit` fp16-safe (`1..1,023` units) Depth-Directed Outlines** |
| **Strategic Zoom (`9/9`)** | — | Smooth `0.32 s` dissolve (`0.42/0.48` hysteresis) → **`0` voxel parts drawn, `150–462+` units in `1` Instanced Icon Draw Call (`<= 4` total DCs, `0` new LRU bakes, `0` env compute/refl DCs)** |
| **AI-Native SDK, Lockstep & Profiling** | Instant PNG decode | `128×128×96` RG8 building loads in **`< 6 ms`**, `trooper`/`mech_walker` load in **`~1 ms`**, `131`-line **`LLM_CONTRACT.md`**, `compute_lockstep_hash()` (`64-bit` FNV-1a across `20/60/144 Hz`), `capture_ai_diagnostic_sheet()` (`2×2` VLM QA PNG), `get_gpu_frame_timings()`, & `rig.run_scene_audit()` |

---

## Release Milestones (`v1.0` → `v1.4.0`)

| Release / Commit | Key Capabilities Delivered |
| :--- | :--- |
| **`v1.0` (`c3fd3b1`)** | Dual-mode `.vsvox` v1 codec (`RG8/RGBA8` + `df_zlib` + `MaterialLUT`), exact Chebyshev $L_\infty$ DF, WebGL2 Path B runtime (`runtime/voxel_gl_runtime.js` + `/runtime/path_b_demo.html`), `/api/vsvox/{build_token}`, and base Godot 4 adapter. |
| **`v1.1` (`5393a80`)** | Godot 4.3+ `RenderingDevice` GLSL 450 Compute Baker (`2×RGBA8` Impostors, `R8` Sun-Relative Shadows, unified `RG16F` mask), `CompositorEffect` outline, `20-float` packed `MultiMesh`, `ChassisSpringODE`, and physical RTS Vertical Slice (`G1–G5`). |
| **`v1.2` (`b4812d7`)** | Phase 4A **`9/9` Strategic Zoom Icon Melt** (`0.32 s`, `0.42/0.48` hysteresis, `icon_class` shapes) in both Godot 4 & WebGL2, plus **`Squat & Dive`** longitudinal acceleration/braking pitch coupling (`G6`). |
| **`v1.2.1` (`1481e90`)** | AI-native Drop-In SDK (`cli.py install-sdk`, `LLM_CONTRACT.md`), `VoxelViewportRig` (`0-Frame` linear HDR `EntityID`, ground-plane texel-snapped camera + Sharp-Bilinear AA, `Ray-March + 8-step Bisection` terrain pick, `run_scene_audit()`), lazy `7-bit` Slot + `1-bit` Select depth-directed outlines, closed-form cross-FPS `ChassisSpringODE`, `get_asset_schema()`, `resolve_sockets_world_vs()`, and warn-once diagnostics (`G7–G8` + `G8-VK`). |
| **Post-`v1.2.1` (`c455821`)** | Pure NumPy+Pillow **`vscsg/1` Parametric CSG DSL** & **Closed-Loop 360° Inverse Reconstruction** (`cli.py build-csg`, `cli.py refine-ref`, `docs/AI_MODEL_BUILDER_CONTRACT.md`), solid-hull `direct_contact` roof-inpaint fix in `engine/splitter.py`, and lazy shader initialization fix in `VoxelWorldBatch3D.gd` for assets registered before `_ready()`. |
| **`v1.3.0` (`edeae30`)** | Phase 5 Living Battlefield (`VoxelEnvironmentModule` + `VoxelDebrisRig`): `1024² @ 1:1 RGBA8` toroidal treads/craters/grass-bend, `512² @ 2vox RG16F` Velocity-Verlet water waves (`ALPHA=0.36`, Sponge Border), `8/9` upside-down underside water reflections (`det=+1`, `0-Frame` lag), `80×80` 4-shell grass (`1 DC`), `2,048` GPU ballistic voxel particles (`1 DC`), `0.2 ms` GPU craters + river-breach flood passability, `6-DOF` flying turrets (`only_part_id` / `hidden_parts`), `16` battle PointLights, and `9/9` auto-sleep (`G9–G12`). |
| **`v1.3.1` (`27a27f5`)** | Phase 6 Hardening, Pixel-Art Craft & Telemetry: `18-bit` orthogonal `MODEL_MATRIX[2]` (`9-bit rel_yaw_384` exact `0.0000°` error, rotor camera-lock, `scale`-invariant damage/treads), world/object-locked `bayer4x4` (`0.05%` boiling), cross-FPS `20/30/60/144 Hz` Lockstep determinism for `VoxelEnvironmentModule` & `VoxelDebrisRig`, saturating ref-counted `wreck_mask`, brick-staggered `8×8` clustered grass, Linear-space **Oklab `ΔL=0` Hue-Shifted Lighting** (bit-exact parity across Godot 4, WebGL2 & Python), `4-stage` fragment volumetric damage (`0%` LRU Atlas pollution, reflected in `8/9` water) + `19-bit` buoyant smoke/sparks, micro-greebled `RG8` `power_factory_128` (`45,139 <= 58K`), shadow AABB early-reject, and 5-pass Vulkan GPU timestamps (`get_gpu_frame_timings()`, `G13-CPU` + `G13-VK`). |
| **`v1.4.0`** | **Unified Engine Core (`Path A → Path B` 2D-Slice Compiler) + Z-Stacked Volumetric Animation (`VSVX v1 + TLV ANIM`) + `462`-Unit Swarm Scaling:** backward-compatible `VSVX v1 + TLV` (`ext_offset/ext_count`, `CHUNK_CRITICAL` reject / `ADVISORY` skip, single Z-stacked `Texture3D(W, D, Z*F)` + `SkinTable`), `cli.py import-slices` (Modes A/B/C + `--watch` live Aseprite hot-reload) & `POST /api/import-slices`, `vscsg/1 + clips` (anti-phase `side-split`, `Hip Bobbing` attach deltas, sparse `socket_deltas`), `trooper.vsvox` (`16` frames / `4` clips, `100%` in `32 px` Slab Tier) & `mech_walker.vsvox` (`3`-part factorized walker), **Atomic Super-Block Recycling**, **Age-Boosted Fanout** + `budget_defer_only` instant snap (`0` chatter), **`16×16` Shared-Memory Tile-Binned Shadows + Night-Safe/Hill-Locked Contact AO** (`~10 ms` for `1,087` quads on llvmpipe!), **`10-bit` fp16-safe EntityID (`1..1,023` units)** + zero ghost OBB outline on prone frame `15`, animated `8/9` water reflections, `reload_vsvox_asset()` + `prewarm_clip()`, `64-bit` `compute_lockstep_hash()`, `capture_ai_diagnostic_sheet()` (`2×2` PNG), full WebGL2 + Studio clip playback parity, and FIFO render-thread RD cleanup (`0` leaked RIDs, `G14-CPU` + `G14-VK`). |

---

## Quick Start

### 1. Launch the Portable Web Studio & Interactive Labs
```bash
pip install -r requirements.txt
uvicorn server:app --host 127.0.0.1 --port 8765
```
- **Main Studio (RTL Arabic / LTR English):** `http://127.0.0.1:8765`
- **Path B WebGL2 Hybrid RTS Lab (150 units):** `http://127.0.0.1:8765/runtime/path_b_demo.html`
- **Path A Canvas2D Sprite-Stack Sandbox:** `http://127.0.0.1:8765/runtime/runtime_demo.html`

### 2. Install the Godot 4.3+ Drop-In SDK into Your Game Project
```bash
python3 cli.py install-sdk --out ../my_rts_game/addons/voxel_path_b --clean
```

### 3. Open or Verify the Included Godot 4.3+ / 4.4+ Vertical Slice
```bash
# Interactive project
godot --path adapters/godot

# Automated verification suite G1–G14 (headless) or live Vulkan (G1–G14 + G8/G11/G12/G13/G14-VK)
godot --headless --quit --path adapters/godot --script res://vertical_slice/tests/verify_vertical_slice.gd
```

---

## Complete Feature Catalog & Examples

### 1. Classic 4-View Orthographic Baking (`Path A` + `Path B` Dual Export)

Bake a horizontal 4-view orthographic sheet (`TOP | SIDE | FRONT | BACK`) with optional **Photo-Hull upper-tier carving**, **auto-aligned front/back**, **automatic articulated part splitting** (`defense_turret`, `heli_rotors`, `warship_guns`), **faction team-color presets** (`atc`, `vid`, `hfs`), and **dual Path A + Path B export** (`metadata.json` + `.vsvox` + `.vsvox.json`).

**Example — Headless CLI bake:**
```bash
# Inspect all built-in RTS presets and faction team presets
python3 cli.py --list-presets

# Bake 4-view sheet -> Path A PNG atlases + Path B .vsvox (with precomputed Chebyshev DF)
python3 cli.py --input tank_views.png \
  --preset defense \
  --asset-id prism_turret \
  --out ./exports/prism_turret \
  --format dual \
  --auto-split defense_turret \
  --faction-team atc \
  --precompute-df on \
  --photo-hull \
  --clean-bg
```

**Example — Path A Godot 4.2+ `SpriteStack2D` usage (`adapters/godot/SpriteStack2D.gd`):**
```gdscript
extends Node2D

@onready var unit: SpriteStack2D = $SpriteStack2D

func _ready() -> void:
	if unit.load_manifest("res://assets/prism_turret/metadata.json") != OK:
		return
	unit.use_team_color = true
	unit.team_color = Color(0.18, 0.77, 0.84)
	unit.dynamic_sun = true
	unit.sun_az_deg = 45.0
	unit.sun_elev_deg = 55.0
	unit.shadow_mode = 0 # 0 = Projected, 1 = Oval, 2 = Off

func fire() -> void:
	var fired: Array[Dictionary] = unit.trigger_fire("", "main")
	for hit in fired:
		if not hit["occluded"]:
			print("Muzzle @ ", hit["position"], " angle=", hit["screen_angle"])
	var exhaust: Dictionary = unit.get_socket_screen_pos("exhaust_l")
	if not exhaust.is_empty():
		print("Exhaust depth=", exhaust["depth"])
```

---

### 2. MagicaVoxel `.vox` & Sculta 3D `.glb` Pipelines + `.vsvox.json` Manifest

Convert MagicaVoxel `.vox` files (single or batch directory, with optional `--sockets-json`) or multi-part Sculta 3D `.glb` bundles directly into lean **`.vsvox` v1** binaries plus an **anti-hallucination `<asset>.vsvox.json` manifest** recording exact `part_ids`, `socket_ids`, `grid_size`, `pivot_xyz`, and `attach_xyz`.

**Example — CLI conversion:**
```bash
# Single .vox file (or directory) with custom 3D sockets JSON
python3 cli.py import-vox path/to/tank.vox \
  --out ../my_rts_game/assets \
  --preset armor \
  --format vsvox \
  --precompute-df on \
  --sockets-json sockets.json

# Multi-part Sculta 3D .glb bundle (model.glb + part_metadata.json)
python3 cli.py import-3d path/to/glb_bundle \
  --out ../my_rts_game/assets \
  --preset armor \
  --format vsvox \
  --precompute-df on
```

**Example — Generated `.vsvox.json` manifest excerpt (`adapters/godot/vertical_slice/assets/grizzly_v2.vsvox.json`):**
```json
{
  "schema": "vsvox-manifest/1",
  "file": "grizzly_v2.vsvox",
  "bytes": 17441,
  "canonical_dz": 1.0,
  "has_precomputed_df": true,
  "has_true_underside": true,
  "part_ids": ["grizzly-hull", "grizzly-turret", "grizzly-gun-0"],
  "socket_ids": ["muzzle_0", "headlight_l", "headlight_r"]
}
```

---

### 3. Single-Image 360° Inverse Reconstruction (`vscsg/1`, `build-csg`, `refine-ref`)

Turn a single orthographic pixel-art sprite or perspective concept-art image into a **360°-consistent, 6-DOF articulated `.vsvox`** using pure `Python + NumPy + Pillow` (zero PyTorch/CUDA dependencies). See [docs/AI_MODEL_BUILDER_CONTRACT.md](docs/AI_MODEL_BUILDER_CONTRACT.md) for the full LLM authoring contract (`85` lines).

Key features included:
- **Parametric `vscsg/1` CSG DSL (`engine/csg_voxel.py`):** 8 mechanical primitives (`box`, `chamfer_box`, `wedge`, `cylinder`, `tube`/`capsule`, `polygon_extrude`, `sphere`/`ellipsoid`, `voxel_list`), self-repairing `csg_validate()`, `roof_locked` turret attachment, dynamic local bounds (zero clipping), and 3D 6-connected floating-dust checks (`--drop-floating`).
- **Inverse Reference Engine (`engine/inverse_ref.py`):** harmonic-free **Grid-Phase Variance Minimization** pixel-scale detection, 3-condition thin-safe `strip_painted_outline` (keeps `1 px` antennas, avoids stripping dark treads), vectorized **`Per-Part OBB 3D DDA`** rendering (zero cracks at `45°`), **`Huber-Chamfer`** pose registration, balanced coordinate-descent fitting with interior **`EdgeChamfer`** + exact set-theoretic `-yaw_ref` (`Excess-Only` for rotated turrets & side radars), normalized **Linear-RGB de-lighting** (`a + g = 1.0`) with cast-shadow ghost inpainting & `Zero-AO²`, and a **4-panel `critic_sheet.png` (`REF | RENDER | DIFF | 360°`) + `diff_audit.json`**.
- **Fixed Solid-Hull Roof Inpainting (`engine/splitter.py`):** updates `albedo_ao_rgb` and `material_ids` across ALL `direct_contact | hollow_cap | reinforce` voxels so solid hulls never show black `(0, 0, 0)` turret rings when the turret rotates.

**Example — Minimal `vscsg/1` JSON (`tank.vscsg.json`):**
```json
{
  "schema": "vscsg/1",
  "asset_id": "light_tank",
  "canonical_dz": 1.0,
  "default_elev_deg": 42.8,
  "parts": [
    {
      "id": "hull", "parent_id": null, "attach_xyz": [0, 0, 0], "mirror_x": true,
      "ops": [
        {"type": "chamfer_box", "min": [-11, -16, 1], "max": [11, 16, 9], "chamfer_xy": 2, "chamfer_z": 1, "color": "#c8d0d8", "color_tag": "armor", "material_id": 1},
        {"type": "box", "min": [8, -17, 0], "max": [13, 17, 7], "mirror_x": true, "color": "#1a1f26", "color_tag": "treads", "material_id": 3}
      ]
    },
    {
      "id": "turret", "parent_id": "hull", "attach_xyz": [0, -1, 9], "attach_mode": "roof_locked", "mirror_x": true,
      "ops": [
        {"type": "chamfer_box", "min": [-6, -7, 0], "max": [6, 6, 6], "chamfer_xy": 2, "chamfer_z": 1, "color": "#a8b4c0", "color_tag": "turret", "material_id": 1}
      ]
    },
    {
      "id": "gun", "parent_id": "turret", "attach_xyz": [0, 6, 3], "mirror_x": true,
      "ops": [
        {"type": "tube", "p0": [0, 0, 0], "p1": [0, 14, 0], "radius": 1.4, "color": "#38404a", "color_tag": "barrel", "material_id": 1}
      ]
    }
  ],
  "sockets": [
    {"id": "muzzle_0", "parent_id": "gun", "kind": "muzzle", "local_offset_px": [0, 14], "local_z_px": 0, "fire_group": "main"}
  ]
}
```

**Example — CLI commands (`build-csg` & `refine-ref`):**
```bash
# 1) Orthographic pixel-art reference -> auto scale + thin-safe outline strip + numeric fit + de-light
python3 cli.py build-csg tank.vscsg.json \
  --ref sprite_ref.png \
  --out ./out_ortho \
  --fit --project-colors --strip-outline auto --projection ortho --drop-floating

# 2) Perspective concept-art reference -> upfront W_proj x H_proj sizing + fit + de-light
python3 cli.py build-csg railgun.vscsg.json \
  --ref concept_tank.png \
  --out ./out_persp \
  --fit --project-colors --projection perspective --target-size 34x44x22 --drop-floating

# 3) Refine an imported .glb/.vox/.vsvox (Pose -> Bounded u_sym Carve -> De-Light -> Splitter -> .vsvox)
python3 cli.py refine-ref raw_model.vox \
  --ref sprite_ref.png \
  --out ./out_refined \
  --split auto --mirror-x --max-carve 2
```

---

### 4. Binary `.vsvox` v1 Codec, Exact Chebyshev $L_\infty$ DF, 16-Entry `MaterialLUT` & Z-Cutaway

Store each part in compact `RG8` (`<= 65,279` skin voxels) or auto-upgraded `RGBA8` `Grid3D` paired with a `2×RGBA8` `SkinTable` (albedo+AO, octahedral 8+8-bit normals `< 0.5°` max error, team/emissive/material bits) and precomputed `zlib` Chebyshev $L_\infty$ distance field (`0` error vs brute force, `< 5 ms` Godot load for `128×128×96`).

**Example — Python encoding, decoding & DF API:**
```python
import json
from pathlib import Path
from engine.csg_voxel import compile_csg_spec, compiled_csg_to_vsvox_bytes
from engine.distance_field import compute_chebyshev_df_3d
from engine.vsvox import decode_vsvox, write_vsvox_file, write_vsvox_manifest

spec = json.loads(Path("tank.vscsg.json").read_text(encoding="utf-8"))
bundle = compile_csg_spec(spec, drop_floating=True)
payload = compiled_csg_to_vsvox_bytes(bundle, precompute_df="on", has_true_underside=True)

vs_path = write_vsvox_file("out/light_tank.vsvox", payload)
manifest = write_vsvox_manifest(vs_path, payload)

decoded = decode_vsvox(payload, build_gpu_grids=True)
df_u8 = compute_chebyshev_df_3d(decoded["parts"][0]["occ"], max_dist=255)
print("Parts:", manifest["part_ids"], "Max DF:", int(df_u8.max()))
```

**Example — Live building Z-Cutaway & construction Re-stack entity properties (Godot 4):**
```gdscript
var factory_ent := {
	"id": "bldg_power_1",
	"asset_id": "power_factory",
	"pos_vs": Vector3(64.0, 32.0, 0.0),
	"is_static_building": true,
	"cutaway_z": 28.0,       # Expose interior (v == 0) above Z=28 (-1.0 = off)
	"restack_spacing": 0.72, # Animate construction / collapse (1.0 = normal)
}
```

---

### 5. Godot 4.3+ Drop-In AI-Native SDK (`install-sdk`, `VoxelViewportRig`, RD Compute)

Install the self-contained SDK (`0` hardcoded `res://` paths — works on `Forward+ / Mobile` with GLSL 450 `RenderingDevice` Compute shaders, `Compatibility` fallback, and `--headless`) and give AI coding agents the `127`-line [LLM_CONTRACT.md](adapters/godot/voxel_path_b/LLM_CONTRACT.md).

**Example — Install, wire `AGENTS.md`, and run headless CI self-audit:**
```bash
python3 cli.py install-sdk --out ../my_rts_game/addons/voxel_path_b --clean

# Add these 2 lines to your game repo's AGENTS.md / CLAUDE.md:
# - Voxel rendering & physics use the VoxelStack Path B Drop-In SDK at `addons/voxel_path_b/`.
# - ALWAYS read `addons/voxel_path_b/LLM_CONTRACT.md` BEFORE editing any scene, camera, unit, or shader.

godot --headless --quit-after 3 --path ../my_rts_game
```

**Example — Minimal working `VoxelViewportRig` scene (`~28` lines, GDScript):**
```gdscript
extends Control

const _Rig := preload("res://addons/voxel_path_b/VoxelViewportRig.gd")
const _Terrain := preload("res://addons/voxel_path_b/HeightMapTerrain.gd")

var rig: Control
var terrain: MeshInstance3D
var lighting := {"sun_az_deg": 315.0, "sun_el_deg": 52.0}

func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	rig = _Rig.new()
	add_child(rig)
	rig.ensure_initialized()
	terrain = _Terrain.new()
	rig.attach_terrain(terrain)

	rig.batch.register_vsvox_asset("grizzly", "res://assets/grizzly_v2.vsvox")
	var schema: Dictionary = rig.batch.get_asset_schema("grizzly")
	print("Parts: ", schema["part_ids"], " Sockets: ", schema["socket_ids"])

	# Always attach 3D VFX / projectiles via rig.add_world_node() (Layer 1)
	var fx := GPUParticles3D.new()
	rig.add_world_node(fx)
	rig.set_camera(Vector3.ZERO, 0.0, 1.0, 42.8)

func _process(delta: float) -> void:
	var ents := [{"id": "u_01", "asset_id": "grizzly", "pos_vs": Vector3.ZERO, "use_team": true, "team_color": Color(0.95, 0.76, 0.16)}]
	var stats: Dictionary = rig.render_frame(ents, lighting, minf(delta, 0.05))
	if stats.get("debug_warnings", 0) > 0:
		print(rig.run_scene_audit(ents, lighting))
```

---

### 6. 6-DOF Articulated Physics, Closed-Form `ChassisSpringODE`, Recoil & 3D Sockets

`ChassisSpringODE.gd` uses an exact **closed-form exponential-trig propagator** (`0.0000000°` drift across `20 / 60 / 144 Hz`), monotonic **Lyapunov `Spring Sleep`**, **`Squat & Dive`** pitch torque from longitudinal acceleration/braking, **`80%` Zero-Gimbal Gyro-Stabilization**, and Gate 4.1 recoil along the child barrel's own frame (`R(q_world^(c))`). Query exact muzzle/exhaust/light positions straight from `.vsvox` via `resolve_sockets_world_vs()`.

**Example — Physics step, Squat & Dive, recoil impulse & socket query (GDScript):**
```gdscript
const _ODE := preload("res://addons/voxel_path_b/ChassisSpringODE.gd")
var tank := _ODE.new()

func _physics_process(delta: float) -> void:
	# longitudinal_accel > 0 -> nose lifts (Squat); < 0 -> nose dives (Dive)
	var accel_vs: float = -45.0 # braking
	tank.step_physics(delta, Callable(terrain, "sample_height"), accel_vs)

func fire_main_cannon() -> void:
	tank.apply_recoil_impulse(2.4)
	var ent: Dictionary = tank.to_batch_entity(
		"tank_01", "grizzly", Color(0.22, 0.56, 0.96), true, true,
		"grizzly-turret", "grizzly-gun-0"
	)
	for sock in rig.batch.resolve_sockets_world_vs("grizzly", ent):
		if str(sock["id"]) == "muzzle_0":
			spawn_shell(sock["world_pos_gd"], sock["world_dir_gd"])
```

---

### 7. HeightMap Terrain, Unified Shadows, Depth-Directed Outlines, Camera & RTS Picking

- **`HeightMapTerrain.gd`:** analytical $O(1)$ height sampling + `set_height_grid()` / `load_from_heightmap_image()` with automatic `mesh_rebuilt` sync to the `EntityID` mirror.
- **Unified `RG16F` Shadows & Multi-Select Outlines:** grounded casters write `G = 0` (zero self-shadow acne); elevated aircraft (`caster_layer: 1`) write `G = altitude` to darken roofs underneath. `EntityID` packs a lazy collision-free **`7-bit` slot (`1..127`) + `1-bit` select flag (`bit 7 = 128`)** for crisp depth-directed green borders even inside multi-selected squads (`0` front-unit eating).
- **Texel-Snapped Camera & Unconditional Picking:** ground-plane texel snapping (`c_render.z ≡ c.z`) eliminates shadow/pixel swim; `Sharp-Bilinear AA` prevents fat-pixel crawling on non-integer displays (`720p`/`1440p`); `screen_to_ground_vs()` uses 1D Ray-March + 8-step Bisection (`< 0.02` vox on `60°` cliffs); `pick_entity_at_screen()` disambiguates overlapping units (e.g. Gunship over Tank) by highest `d_cam`.

**Example — Custom terrain, mouse pan, cliff pick & box-select (GDScript):**
```gdscript
# 1. Load custom heightmap (auto-updates EntityID mirror via terrain.mesh_rebuilt)
terrain.load_from_heightmap_image(height_img, 48.0, 8.0, 0.0)

# 2. Smooth ground-plane camera pan (delta_px from InputEventMouseMotion.relative)
var pan_xy: Vector2 = rig.screen_delta_to_world_pan(delta_px)
cam_center_vs -= Vector3(pan_xy.x, pan_xy.y, 0.0)
rig.set_camera(cam_center_vs, cam_yaw_rad, cam_zoom, 42.8)

# 3. Exact terrain intersection & camera-depth-sorted unit picking / box select
var ground_pt: Vector3 = rig.screen_to_ground_vs(mouse_pos, Callable(terrain, "sample_height"))
var hit_ent: Dictionary = rig.pick_entity_at_screen(mouse_pos, entities)
var squad: Array[Dictionary] = rig.query_entities_in_rect(drag_rect, entities)
```

---

### 8. Strategic Zoom Icon Melt (`9/9` — Godot 4 & WebGL2)

Zooming out past `0.42` smoothly dissolves 3D models into crisp procedural tactical icons over **`0.32 s`** (`0.42 / 0.48` hysteresis prevents edge chatter): **`0` voxel parts drawn, `150–400` units in `1` Instanced Icon Draw Call (`<= 4` total frame DCs, `0` new LRU bakes)**. Supports distinct icon classes (`0 = "armor"`, `1 = "aircraft"`, `2 = "building"`).

**Example — Triggering strategic icon melt (Godot 4 & WebGL2):**
```gdscript
# Godot 4: pass icon_class optionally (auto-inferred from caster_layer / is_static_building)
var ents := [
	{"id": "tank_1", "asset_id": "grizzly", "pos_vs": Vector3(-20, 0, 0), "icon_class": 0},
	{"id": "heli_1", "asset_id": "gunship", "pos_vs": Vector3(0, 0, 48), "caster_layer": 1, "icon_class": 1},
	{"id": "hq_1",   "asset_id": "power_factory", "pos_vs": Vector3(40, 0, 0), "is_static_building": true, "icon_class": 2},
]
rig.set_camera(Vector3.ZERO, 0.0, 0.35, 42.8) # <= 0.42 melts all units in 0.32 s
```

```js
// WebGL2 / Node.js: standalone hysteresis controller (runtime/voxel_gl_runtime.js)
import { StrategicIconController } from "./runtime/voxel_gl_runtime.js";

const iconCtrl = new StrategicIconController();
iconCtrl.step(0.35, 0.16); // meltRaw -> 0.50 (mid-dissolve, suppresses new LRU bakes)
iconCtrl.step(0.35, 0.20); // meltRaw -> 1.00 (0 voxel parts drawn, 1 icon draw call)
```

---

### 9. WebGL2 Path B Reference Runtime & FastAPI REST API

**Example — Embedding `VoxelGLRenderer` (`runtime/voxel_gl_runtime.js`):**
```js
import { createProceduralVsvoxAsset } from "./runtime/vsvox_loader.js";
import { VoxelGLRenderer } from "./runtime/voxel_gl_runtime.js";

const canvas = document.getElementById("gl-canvas");
const renderer = new VoxelGLRenderer(canvas, { shaderBaseUrl: "./runtime/shaders" });
await renderer.init();
renderer.registerAsset("tank", createProceduralVsvoxAsset("tank"));

const tel = renderer.renderFrame({
  entities: [{ id: "t_0", assetId: "tank", x: 0, y: 0, z: 0, yawRad: 0.78, useTeam: true, teamRgb: [0.18, 0.77, 0.84], selected: true }],
  camera: { centerX: 0, centerY: 0, yawRad: 0.35, elevRad: (42.8 * Math.PI) / 180, pixelScale: 2, isTurning: false },
  lighting: { sunAzDeg: 315, sunElevDeg: 52, sunColor: [1, 0.96, 0.88], ambientColor: [0.35, 0.39, 0.46], shadowStrength: 0.58 },
  options: { outlineMode: 1, bloomStrength: 0.45, shadows: true, debugTint: false, paletteLock: false, inspectMode: 0 },
  dtSec: 0.016,
});
console.log("Draw Calls:", tel.drawCallsTotal, "Shadow format:", tel.shadowFormat);
```

**Example — FastAPI REST endpoints (`server.py`, default `http://127.0.0.1:8765`):**
```bash
# Health, presets, and 16-entry MaterialLUT
curl http://127.0.0.1:8765/api/health
curl http://127.0.0.1:8765/api/materials

# Upload a 4-view sheet (or .vox), preview -> fetch live binary .vsvox, and export dual bundle
curl -F "file=@tank_views.png" http://127.0.0.1:8765/api/upload
curl -X POST http://127.0.0.1:8765/api/build-preview \
  -H "Content-Type: application/json" \
  -d '{"asset_id":"tank_views","pipeline_preset":{"category":"defense","slice_count":28},"quality":"draft"}'
curl -o live.vsvox http://127.0.0.1:8765/api/vsvox/<build_token>
curl -X POST http://127.0.0.1:8765/api/export \
  -H "Content-Type: application/json" \
  -d '{"asset_id":"tank_views","export_format":"dual","precompute_df":"on"}'
```

---

### 10. Living Battlefield (`VoxelEnvironmentModule`, `8/9` Water Reflections, Waves, Grass, Particles & `6-DOF` Debris)

Opt in with **one line** (`rig.enable_environment(...)`) without touching `.vsvox` or bloating the core SDK:
- **`8/9` Real Upside-Down Water Reflections (`WaterReflectionViewport`, `det = +1`, `0-Frame` lag):** ray-marches the true underside (aircraft bellies, landing skids, damaged hulls) into Layer 4, clipped cleanly at the waterline and auto-culled when no water is on screen.
- **Dual-Resolution Toroidal GPU Compute Fields (`1/60 s` Lockstep across `20 / 30 / 60 / 144 Hz`):**
  - `env_surf` (`1024² @ 1:1 RGBA8_UNORM`): crisp `1`-voxel tank treads, crater scorch marks, and radial grass-bend memory with deterministic integer counter decay.
  - `env_wave` (`512² @ 2 vox RG16F`): Velocity-Verlet shallow-water PDE (`ALPHA = 0.36`, Sponge Border, zero wrap-around ghosting) driven by wakes, rotor downwash, artillery blasts, and GPU particle river splashes.
- **`0.2 ms` GPU Crater Deformation & River-Breach Flood Passability:** `env.stamp_crater()` updates `HeightMapTerrain`'s `RG32F` GPU texture in `< 0.25 ms` with **zero mesh rebuilds**, automatically flooding breached river banks and updating `terrain.is_flooded()` / `terrain.get_passability_info(x, y, amphibious)`.
- **Brick-Staggered `8×8` Clustered Grass (`1 DC`, `O(1)`):** 4 height shells of `3–5 px` organic tufts + `12%` warm-ochre reed tufts + calm negative space, bending under blasts and helicopter downwash.
- **`2,048` `19-bit` GPU Voxel Particles (`1 DC`) & `6-DOF` Detached Wreck Debris (`VoxelDebrisRig`):** ballistic voxel debris (sampling `.vsvox` `SkinTable` colors), rising `buoyant_smoke` (`+14 vox/s²`), self-lit `emissive_spark` sparks, and lockstep `6-DOF` tumbling turrets that splash into rivers, settle back into `IMPOSTOR` mode, and register/unregister ref-counted tactical cover in `terrain.wreck_mask`.
- **`9/9` Auto-Sleep:** automatically pauses all environment compute & water reflection passes at strategic zoom (`0` env DCs, `0.00 ms` compute).

**Example — Enabling the full Living Battlefield in Godot 4:**
```gdscript
# 1. Carve a river channel before enabling the environment
terrain.carve_river_channel(-62.0, 36.0, 9.0, 14.0, 0.0) # river_y, half_width, depth, meander, water_z
rig.attach_terrain(terrain)

# 2. Single-line opt-in for water reflections, waves, clustered grass, particles & 6-DOF debris
var env := rig.enable_environment({
	"water_level_z": 0.0,
	"water_reflections": true,
	"grass": true,
	"grass_density": 0.72,
	"particles": true,
	"water_bbox_xy": Rect2(-512.0, -140.0, 1024.0, 180.0),
})

# 3. Real-time artillery crater breaching a river bank (< 0.25 ms, 0 mesh rebuilds!)
var breach: Dictionary = env.stamp_crater(Vector2(-58.0, -24.0), 22.0, 9.0)
if breach["breached_water"]:
	var pass_tank: Dictionary = terrain.get_passability_info(-58.0, -24.0, false) # BLOCKED (flooded)
	var pass_amph: Dictionary = terrain.get_passability_info(-58.0, -24.0, true)  # PASSABLE (amphibious)
	print("Flooded=", terrain.is_flooded(-58.0, -24.0), " tank=", pass_tank, " amph=", pass_amph)

# 4. Push continuous emitters (deduplicated 1.00x across 20/30/60/144 Hz via stable "id")
#    type: 0=tread, 1=wake, 2=downwash, 3=one-shot blast
env.push_emitter({"id": "gs_0", "pos_vs": Vector3(12, -60, 0), "radius": 42.0, "dir_xy": Vector2.ZERO, "strength": 1.2, "type": 2})

# 5. Spawn voxel debris, buoyant smoke, and self-lit sparks
env.spawn_particles({"count": 32, "pos_vs": Vector3(-18, 4, 10), "speed": 48.0, "spread_z": 52.0, "life": 2.2, "size": 2, "asset_id": "grizzly"})
env.spawn_particles({"count": 6,  "pos_vs": Vector3(-18, 4, 12), "speed": 4.0,  "spread_z": 12.0, "life": 1.8, "size": 2, "buoyant_smoke": true, "color": Color(0.18, 0.18, 0.20)})
env.spawn_particles({"count": 8,  "pos_vs": Vector3(-18, 4, 11), "speed": 18.0, "spread_z": 28.0, "life": 0.6, "size": 1, "emissive_spark": true, "color": Color(1.0, 0.55, 0.15)})
```

---

### 11. Pixel-Art Craft (`Oklab ΔL=0` Lighting, `32` PointLights, Volumetric Damage & 5-Pass Vulkan GPU Profiling)

- **Linear-Space `Oklab ΔL=0` Hue-Shifted Ramp (`hue_shift_strength` & `shading_bands`):** shifts shadowed surfaces toward cool indigo and sunlit peaks toward warm gold while preserving exact perceptual lightness (`ΔL == 0.0`, `0 NaN` at extreme colors), boosting pre-outline unit/terrain contrast by **`+34.8%` at Noon (`0.141 → 0.190`)** and **`+46.0%` at Dusk (`0.126 → 0.184`)**, with bit-exact parity (`< 1e-4`) across **Godot 4**, **WebGL2**, and **Python Studio**.
- **World/Object-Locked `bayer4x4` Dithering:** eliminates screen-door crawling during sub-pixel/integer pans (`MainCrossBoil = 0.05%`, `1280×720` non-integer boil `= 0.04%`).
- **Up to `32` Dynamic Battle `point_lights` (`0` Extra DCs):** single-pass muzzle flashes, explosions, and reactor glow across units, terrain, water, grass, and particles.
- **4-Stage Progressive 3D Volumetric Damage (`damage_level: 0.0..1.0`):** fragment-space `2×2×2` part-local chipping, scorching, and glowing embers across both Impostors and OBBs (and `8/9` water reflections) with **`0` LRU Atlas pollution**, **`0` extra DCs**, **`0` outline breakage**, and automatic rising buoyant smoke + sparks when `damage_level >= 0.45`.
- **5-Pass Real Vulkan GPU Timestamps (`get_gpu_frame_timings()`):** measure `main_gpu_ms`, `eid_gpu_ms`, `refl_gpu_ms`, `env_compute_ms`, `baker_compute_ms`, and `total_gpu_ms` directly from Godot's `RenderingServer` + `RenderingDevice`.

**Example — Dusk Battle Lightfield + 5-Pass Vulkan GPU Profiler (GDScript):**
```gdscript
var dusk_lighting := {
	"sun_az_deg": 248.0,
	"sun_el_deg": 32.0,
	"sun_color": Vector3(0.90, 0.52, 0.34),
	"ambient_color": Vector3(0.18, 0.22, 0.32),
	"shadow_strength": 0.62,
	"shading_bands": 5,         # 0 restores smooth v1.2.1 shading
	"hue_shift_strength": 0.38, # Oklab ΔL=0 cool-shadow / warm-highlight ramp
	"point_lights": [
		{"pos_vs": Vector3(-18.0, 4.0, 14.0),  "radius": 84.0, "color": Color(1.0, 0.55, 0.18), "intensity": 1.5},
		{"pos_vs": Vector3(-134.0, 56.0, 32.0), "radius": 90.0, "color": Color(0.26, 0.84, 1.0), "intensity": 1.4},
	],
}

# Enable real 5-pass Vulkan GPU timestamps (let >= 6 frames settle before reading)
rig.set_gpu_profiling(true)
# ... after rendering >= 6 frames ...
var gpu: Dictionary = rig.get_gpu_frame_timings()
print("GPU [%s | sw=%s]: total=%.2fms (main=%.2f eid=%.2f refl=%.2f env=%.2f baker=%.2f)" % [
	gpu["adapter_name"], str(gpu["is_software_vulkan"]), gpu["total_gpu_ms"],
	gpu["main_gpu_ms"], gpu["eid_gpu_ms"], gpu["refl_gpu_ms"], gpu["env_compute_ms"], gpu["baker_compute_ms"],
])
```

---

### 12. Volumetric Animations, 2D Slice / Aseprite Bridge & `462`-Unit Swarm Scaling (`v1.4.0`)

`v1.4.0` unites classic **2D Sprite-Stacking authoring** with **Path B's full 3D GPU core** — zero duplicate 2D engine, 100% binary backward compatibility with `v1.0–v1.3.1`:

- **2D Slice / Aseprite → `.vsvox` Live Compiler (`cli.py import-slices` & `POST /api/import-slices`):**
  - **Mode A:** Existing Path A `metadata.json` + `C·N·E·T` PNG bundle → instant Path B `.vsvox`.
  - **Mode B:** Raw 2D slice strip or frame-by-slice PNG grid (with optional `_normal / _emissive / _team` sidecars) → `.vsvox` with foot-anchored union bounds & exact $L_\infty$ DF.
  - **Mode C:** Folder of named clip PNGs (`idle.png`, `walk.png`, `fire.png`, `die.png`) → single Z-stacked `VSVX v1 + TLV ANIM` `.vsvox` (`<= 64` frames, `Z * F <= 2048`).
  - **`--watch` Live Hot-Reload:** watches the folder/file and atomically rebuilds `.vsvox` on every Aseprite/Pixelorama save (`batch.reload_vsvox_asset()` swaps textures cleanly across all 3 OBB materials & invalidates LRU slots).
- **`32 px` Infantry Slab Tier + Atomic Super-Block Recycling + Age-Boosted Fanout:**
  - Tight per-frame centering packs **100% of `trooper.vsvox` (`16` frames × `16` facings)** into the `32 px` tier (`<= 30×30 px` usable = `4,096` cells per `2048²` page = **`4×` infantry capacity!**).
  - Empty `Super-Blocks` (`used == 0`) recycle atomically between tiers (`0` fragmentation), and `2 FIFO + 6 Top-Fanout` scheduling + `budget_defer_only` instant snap eliminates army-spawn OBB spikes and chatter.
- **`16×16` Shared-Memory Tile-Binned Shadows + Night-Safe & Hill-Locked Contact AO:**
  - `voxel_shadow_compose.glsl` bins up to `512` shadow/AO quads per `16×16` screen tile in `shared` memory (`1,087` quads in **`~10.25 ms`** on software llvmpipe!) and packs `R = (has_sun ? 1.0 : 0.0) + contact_ao`, keeping soft grounded Contact AO visible even at **Night (`shadow_strength == 0.0`)** and on **raised plateaus (`Z = +12`)** with **`0%` unit self-shadow acne**.
- **`10-bit` fp16-Safe `EntityID` (`1..1,023` Visible Units) + Zero Ghost OBB Outline:**
  - Packs `slot10` (`1..1,023`) + `select` (`bit 10`) in `[0..2047]` (`0 ULP` error even on Mobile `fp16`), split across `R` and `G` channels, while decoding `frame_idx6` inside `voxel_entity_id.gdshader` and `8/9` water reflections so prone soldiers and walking mechs have exact real-time silhouettes everywhere.
- **Lockstep Desync Hash & `2×2` AI Diagnostic Sheet:**
  - `rig.compute_lockstep_hash(entities, odes)` returns a deterministic `64-bit` FNV-1a multiplayer hash (`20 / 60 / 144 Hz` identical, `(-q == q)` sign-invariant, entity-order-invariant).
  - `rig.capture_ai_diagnostic_sheet("diag.png")` exports a single `2×2` PNG (`Final | EntityID | RG16F Shadow+ContactAO | 8/9 Reflections`) for VLM/agent inspection.

**Example — CLI 2D Slice import (`--watch`) & REST `/api/import-slices`:**
```bash
# Mode C: compile named Aseprite clip PNGs (idle.png, walk.png, fire.png, die.png) + watch for live edits
python3 cli.py import-slices ./my_trooper_slices \
  --out ../my_rts_game/assets \
  --asset-id shock_trooper \
  --slice-size 16x16 \
  --watch

# REST API: upload PNG strip/clips or ZIP directly into live Path B WebGL2 Studio preview
curl -F "files=@walk.png" -F "asset_id=shock_trooper" -F "slice_w=16" -F "slice_h=16" -F "frames=6" \
  http://127.0.0.1:8765/api/import-slices
```

---

### 13. Practical Per-Model Cookbook (Trooper, Mech Walker, Grizzly Tank, Assault Gunship, Power Factory 128 & WebGL2)

All **five** reference `.vsvox` models live in `adapters/godot/vertical_slice/assets/` alongside their `.vsvox.json` manifests and can be regenerated deterministically at any time:

```bash
python3 scripts/build_vertical_slice_assets.py
```

| Shipped Model (`.vsvox`) | Size & Format | Exact `part_ids` (`W×D×Z`, Frames) | Exact `socket_ids` / `clips` | Signature Capabilities Demonstrated |
| :--- | :---: | :--- | :--- | :--- |
| **`trooper.vsvox`** (`v1.4.0` Infantry Squad) | `9.2 KB` · `RG8` · `VSVX v1 + TLV ANIM` | `trooper-body` (`18×20×17`, **`16` frames**, `100%` `32 px` Slab Tier) | `muzzle_0` (sparse deltas) · `idle / walk / fire / die` | `300`-trooper swarm in **`8` total DCs**, `10-bit` EntityID (`1..1,023`), zero ghost OBB outline on prone `die` frame `15`, Night-Safe Contact AO, & `prewarm_clip()` |
| **`mech_walker.vsvox`** (`v1.4.0` Factorized Mech) | `15.0 KB` · `RG8` · `VSVX v1 + TLV ANIM` | `mech-legs` (`6` anti-phase stride frames), `mech-torso` (`1` frame), `mech-gun-0` (`1` frame) | `muzzle_0` · `walk` (`6` frames) | Factorized animated legs + independent `360°` aiming torso + **`Hip Bobbing`** (`+2.0` vox `attach_deltas`) + animated `8/9` water reflections |
| **`grizzly_v2.vsvox`** (Heavy Battle Tank) | `17.4 KB` · `RG8` · `has_true_underside: true` | `grizzly-hull` (`28×38×17`), `grizzly-turret` (`18×22×16`), `grizzly-gun-0` (`3×17×4`) | `muzzle_0`, `headlight_l`, `headlight_r` | `ChassisSpringODE` (`Squat & Dive` + `80%` Gyro), Gate 4.1 recoil, `mat_id=5` animated treads, `4-stage` volumetric damage, `6-DOF` flying turret + ref-counted wreck cover |
| **`gunship.vsvox`** (Assault Helicopter) | `8.9 KB` · `RG8` · `has_true_underside: true` | `gunship-hull` (`24×36×13`), `gunship-rotor` (`30×30×3`) | `wing_l`, `wing_r` | `caster_layer: 1` elevated roof shadows, `540°/s` camera-locked `rotor_blur` (`100% IMPOSTOR`), `6-DOF` banking, `8/9` underside reflection, & river downwash ripples |
| **`power_factory_128.vsvox`** (Micro-Greebled Building) | `224.3 KB` · `RG8` · Gate V8 `< 6 ms` | `power-factory-main` (`128×128×96`, **`45,139 <= 58K`** skin + 3D AO) | `[]` | `is_static_building: true` (`384` facings + hex icon), live `cutaway_z`, `restack_spacing` build anim, & `damage_level` structural burn |
| **WebGL2 Procedural Trio** (`"tank"`, `"gunship"`, `"powerplant"`) | Runtime JS (`vsvox_loader.js`) | `tank` (3 parts), `gunship` (2 parts), `powerplant` (1 part) | `muzzle_0` / `nav_light` | Zero-asset browser sandbox + full WebGL2 `TLV ANIM` / `32 px` LRU / Clip Playback Studio parity |

#### Practical Example 0 — Volumetric Infantry (`trooper.vsvox`) & Factorized Mech Walker (`mech_walker.vsvox`) (`v1.4.0`)
```gdscript
rig.batch.register_vsvox_asset("trooper", "res://vertical_slice/assets/trooper.vsvox")
rig.batch.register_vsvox_asset("mech_walker", "res://vertical_slice/assets/mech_walker.vsvox")

# Optional: pre-warm trooper walk clip across 16 facings before spawning a 300-unit wave (0 first-frame OBB spike!)
rig.batch.prewarm_clip("trooper", "walk", cam_yaw_rad, 42.8, 16)

var ents := [
	# Infantry trooper: plays deterministic "walk" clip with Hill-Locked & Night-Safe Contact AO
	{
		"id": "inf_001", "asset_id": "trooper",
		"pos_vs": Vector3(-36.0, 22.0, terrain.sample_height(-36.0, 22.0)),
		"quat_vs": Quaternion(Vector3(0, 0, 1), deg_to_rad(30.0)),
		"clip": "walk", "clip_time": elapsed_sec,
		"contact_ao": true, "contact_ao_strength": 0.42,
		"use_team": true, "team_color": Color(0.95, 0.76, 0.16),
	},
	# Factorized Mech Walker: 6-frame animated legs drive automatic Hip Bobbing on the rigid 360° aiming torso!
	{
		"id": "mech_001", "asset_id": "mech_walker",
		"pos_vs": Vector3(14.0, -28.0, terrain.sample_height(14.0, -28.0)),
		"quat_vs": Quaternion(Vector3(0, 0, 1), deg_to_rad(-20.0)),
		"clip": "walk", "clip_time": elapsed_sec,
		"part_poses": {"mech-torso": {"yaw_rad": aim_yaw_rad}}, # Independent 360° torso tracking!
		"use_team": true, "team_color": Color(0.24, 0.72, 0.98),
	},
]
rig.render_frame(ents, dusk_lighting, delta)

# Multiplayer Lockstep desync check & VLM/Agent 2x2 QA Sheet
var desync_hash: int = rig.compute_lockstep_hash(ents, [tank_ode])
rig.capture_ai_diagnostic_sheet("user://qa_2x2_sheet.png")
```

#### Practical Example A — Heavy Battle Tank (`grizzly_v2.vsvox`): Driving, Treads, Cannon Recoil, Volumetric Damage & Turret Blow-Off
```gdscript
rig.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
var ode := preload("res://addons/voxel_path_b/ChassisSpringODE.gd").new()

# 1. Active combat tank with closed-loop treads, turret aim, recoil, and mid-stage damage
ode.step_physics(delta, Callable(terrain, "sample_height"), -38.0) # braking -> Dive
var tank_ent: Dictionary = ode.to_batch_entity(
	"tank_alpha", "grizzly", Color(0.95, 0.76, 0.16), true, true,
	"grizzly-turret", "grizzly-gun-0"
)
tank_ent["tread_phase"] = fposmod(ode.tread_phase, 4.0)            # animates mat_id=5 rubber tracks in IMPOSTOR mode
tank_ent["recoil_by_part"] = {"grizzly-gun-0": {"offset_px": 3.5}} # Gate 4.1 bore-axis recoil
tank_ent["damage_level"] = 0.67                                    # charred armor + embers + auto buoyant smoke/sparks

# Query live muzzle & headlights in world space for VFX/PointLights
var muzzle: Dictionary = rig.batch.get_socket_world_vs("grizzly", tank_ent, "muzzle_0")
if not muzzle.is_empty():
	spawn_shell(muzzle["world_pos_gd"], muzzle["world_dir_gd"])

# 2. On lethal hit: convert hull into a burning wreck + launch its detached turret in 6-DOF!
var wreck_ent := {
	"id": "tank_alpha", "asset_id": "grizzly",
	"pos_vs": tank_ent["pos_vs"], "quat_vs": tank_ent["quat_vs"],
	"use_team": true, "team_color": Color(0.95, 0.76, 0.16),
	"damage_level": 1.0,
	"hidden_parts": ["grizzly-turret", "grizzly-gun-0"], # leave only the scorched hull on ground
}
env.spawn_detached_part({
	"id": "tank_alpha_turret_debris", "asset_id": "grizzly", "part_id": "grizzly-turret",
	"pos_vs": (tank_ent["pos_vs"] as Vector3) + Vector3(0.0, 0.0, 12.0),
	"vel_vs": Vector3(14.0, -48.0, 42.0), "ang_vel_vs": Vector3(6.2, -3.8, 4.5),
	"team_color": Color(0.95, 0.76, 0.16),
})
```

#### Practical Example B — Assault Gunship (`gunship.vsvox`): Banking Flight, Camera-Locked Rotor Blur, Roof Shadows, `8/9` Reflection & Downwash
```gdscript
rig.batch.register_vsvox_asset("gunship", "res://vertical_slice/assets/gunship.vsvox")

var rotor_yaw: float = fposmod(elapsed_sec * deg_to_rad(540.0), TAU)
var q_bank: Quaternion = (
	Quaternion(Vector3(0, 0, 1), deg_to_rad(-22.0)) # heading yaw
	* Quaternion(Vector3(1, 0, 0), deg_to_rad(-10.0)) # nose-down forward pitch
).normalized()

var gunship_ent := {
	"id": "gunship_01",
	"asset_id": "gunship",
	"pos_vs": Vector3(12.0, -60.0, 26.0), # hovering 26 voxels above the river
	"quat_vs": q_bank,
	"caster_layer": 1,                    # elevated caster: writes G=altitude to darken roofs below + aircraft icon in 9/9
	"use_team": true,
	"team_color": Color(0.24, 0.72, 0.98),
	"part_poses": {
		"gunship-rotor": {
			"yaw_rad": rotor_yaw,         # Pure-Yaw exemption -> stays 100% IMPOSTOR even at 540°/s!
			"rotor_blur": 0.85,           # camera-yaw-locked motion streaks
			"cast_shadow": false,         # avoid noisy spinning-blade shadow flicker
		}
	},
}

# Push downwash ripples onto the river & grass beneath the gunship (1.00x Lockstep across 20/30/60/144 Hz)
env.push_emitter({
	"id": "gunship_01_wash", "pos_vs": Vector3(12.0, -60.0, 0.0),
	"radius": 42.0, "dir_xy": Vector2.ZERO, "strength": 1.2, "type": 2,
})

# Fire twin wing rockets from exact .vsvox sockets (`wing_l` and `wing_r`)
for sock_id in ["wing_l", "wing_r"]:
	var pod: Dictionary = rig.batch.get_socket_world_vs("gunship", gunship_ent, sock_id)
	if not pod.is_empty():
		spawn_rocket(pod["world_pos_gd"], pod["world_dir_gd"])
```

#### Practical Example C — Micro-Greebled Power Factory (`power_factory_128.vsvox`): `384` Facings, Live `Z`-Cutaway, Construction Re-Stack & Damage
```gdscript
rig.batch.register_vsvox_asset("power_factory", "res://vertical_slice/assets/power_factory_128.vsvox")

var fx: float = -134.0
var fy: float = 56.0
var factory_ent := {
	"id": "hq_power_01",
	"asset_id": "power_factory",
	"pos_vs": Vector3(fx, fy, terrain.sample_height(fx, fy) - 2.0), # slight foundation embed on slopes
	"quat_vs": Quaternion.IDENTITY,
	"is_static_building": true,   # 384 facings (0.9375° step) + building hex icon in 9/9 view
	"use_team": true,
	"team_color": Color(0.22, 0.56, 0.94),
	"cutaway_z": -1.0,            # set e.g. 42.0 to slice the roof & expose interior_rgb (v == 0)
	"restack_spacing": 1.0,       # animate 0.35 -> 1.0 during construction or collapse
	"damage_level": 0.33,         # 0.0 intact -> 0.33 chipped -> 0.67 charred+smoke -> 1.0 ruined
}
```

#### Practical Example D — WebGL2 Multi-Model Scene (`"tank"`, `"gunship"`, `"powerplant"`) with `v1.3.1` `Oklab ΔL=0` Lighting
```js
import { createProceduralVsvoxAsset } from "./runtime/vsvox_loader.js";
import { VoxelGLRenderer } from "./runtime/voxel_gl_runtime.js";

const renderer = new VoxelGLRenderer(document.getElementById("gl-canvas"), { shaderBaseUrl: "./runtime/shaders" });
await renderer.init();

renderer.registerAsset("tank", createProceduralVsvoxAsset("tank"));
renderer.registerAsset("gunship", createProceduralVsvoxAsset("gunship"));
renderer.registerAsset("powerplant", createProceduralVsvoxAsset("powerplant"));

const entities = [
  { id: "t_0",  assetId: "tank",       x: -24, y: 12,  z: 0,  yawRad: 0.78, useTeam: true, teamRgb: [0.95, 0.76, 0.16], selected: true },
  { id: "gs_0", assetId: "gunship",    x: 18,  y: -14, z: 32, yawRad: -0.4, useTeam: true, teamRgb: [0.24, 0.72, 0.98], casterLayer: 1 },
  { id: "pp_0", assetId: "powerplant", x: -72, y: -18, z: 0,  yawRad: 0.0,  useTeam: true, teamRgb: [0.22, 0.56, 0.94], isStaticBuilding: true },
];

renderer.renderFrame({
  entities,
  camera: { centerX: 0, centerY: 0, yawRad: 0.35, elevRad: (42.8 * Math.PI) / 180, pixelScale: 2, isTurning: false },
  lighting: { sunAzDeg: 248, sunElevDeg: 32, sunColor: [0.90, 0.52, 0.34], ambientColor: [0.18, 0.22, 0.32], shadowStrength: 0.62, hueShiftStrength: 0.38 },
  options: { outlineMode: 1, bloomStrength: 0.45, shadows: true },
  dtSec: 0.016,
});
```

---

## Live Studio & Vulkan `v1.4.0` Visual Showcase

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/media/v14_infantry_mech_showcase.png" alt="v1.4.0 Live Vulkan 1.4 462-Unit Swarm Showcase — 300 Troopers, 12 Mech Walkers, 150 Vehicles, Contact AO & 8 Draw Calls" width="100%" /><br />
      <sub><strong>Godot 4.4.1 Vulkan <code>v1.4.0</code> 462-Unit Swarm</strong> — <code>300</code> Animated Troopers (<code>32 px</code> Tier), <code>12</code> Mech Walkers (<code>Hip Bobbing</code>), <code>150</code> Vehicles, <code>16×16</code> Tile-Binned Shadows + Contact AO &amp; <strong><code>8</code> Draw Calls</strong></sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/media/v14_ai_diagnostic_sheet.png" alt="v1.4.0 2x2 AI Diagnostic Sheet — Final, 10-bit EntityID, RG16F Shadow+ContactAO, and 8/9 Reflections" width="100%" /><br />
      <sub><strong><code>rig.capture_ai_diagnostic_sheet()</code> (2×2 QA PNG)</strong> — Final Composite · <code>10-bit</code> fp16-Safe EntityID · <code>RG16F</code> Sun+ContactAO Mask · <code>8/9</code> Animated Reflections</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="docs/media/v131_battlefield_noon.png" alt="v1.3.1 Live Vulkan 1.4 Noon Showcase — Clustered Grass, Oklab Lighting, 8/9 Reflections & Micro-Greebled Factory" width="100%" /><br />
      <sub><strong>Godot 4.4.1 Vulkan Noon</strong> — Micro-Greebled <code>RG8</code> Factory, <code>8×8</code> Clustered Grass, <code>8/9</code> Gunship Reflection, Amphibious Waterline Clip &amp; <code>Oklab ΔL=0</code> Contrast (<code>0.190</code>)</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/media/v131_battlefield_dusk_damage.png" alt="v1.3.1 Live Vulkan 1.4 Dusk Torture Frame — 150 Units, 16 PointLights, Volumetric Damage, Smoke & 12 Draw Calls" width="100%" /><br />
      <sub><strong>Godot 4.4.1 Vulkan Dusk Torture Frame</strong> — <code>150</code> Units, <code>16</code> PointLights, <code>4-Stage</code> Volumetric Damage + Buoyant Smoke, <code>6-DOF</code> Flying Turret Splash &amp; <code>12</code> Draw Calls</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="docs/media/demo_turntable_modes.gif" alt="360° Sprite-Stack Turntable, PBR Maps and Exploded Z-Slices" width="100%" /><br />
      <sub><strong>360° Turntable · Shaded / Normal / Emissive · Exploded Z-Slices</strong></sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/media/demo_rts_runtime.gif" alt="Standalone RTS Runtime Sandbox — Hybrid Sorting, Recoil and Re-stack" width="100%" /><br />
      <sub><strong>Standalone RTS Runtime · Hybrid Depth Sorting · Recoil · Re-stack</strong></sub>
    </td>
  </tr>
</table>

<p align="center">
  <img src="docs/media/studio_desktop_overview.png" alt="VoxelStack Studio Desktop Overview" width="100%" /><br />
  <sub><strong>Desktop Studio</strong> — 4-View Inspector, <code>Z-Stack Rail</code>, <code>Cross-View Z-Line</code>, Z-Slice Touch-Up &amp; Live Path B Viewport</sub>
</p>

---

## Verification & Automated Test Matrix

Run the full cross-language verification matrix from the repository root:

```bash
# 1. Python suites: .vsvox codec/DF/CLI/SDK/Oklab + vscsg/1 inverse + v1.4.0 TLV ANIM/slices/API (20 tests)
python3 -m unittest discover -s tests -p "test_*.py" -v

# 2. Node.js WebGL2 math, LRU, Handback, 6-DOF Recoil, Shadows, 9/9 Icons, Oklab & v1.4.0 TLV ANIM/32px/SB parity (9 tests)
node --test tests/test_runtime_gl_math.mjs

# 3. JS syntax validation across all runtime & frontend modules
for f in runtime/*.js frontend/*.js; do node --check "$f" || exit 1; done

# 4. Godot 4.4.1 Vertical Slice & Drop-In SDK Gates G1–G14 (headless)
godot --headless --quit --path adapters/godot --script res://vertical_slice/tests/verify_vertical_slice.gd

# 5. Godot 4.4.1 Live Vulkan Forward+ Gates G1–G14 + G8/G11/G12/G13/G14-VK (462 units, 16x16 tiles, 10-bit EID, Contact AO & 0 leaked RIDs)
xvfb-run -a env VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/lvp_icd.json GODOT_SILENCE_ROOT_WARNING=1 \
  godot --rendering-driver vulkan --audio-driver Dummy --path adapters/godot --script res://vertical_slice/tests/verify_vertical_slice.gd
```

---

## Directory Structure

```text
sprite_stack_studio/
├── VERSION                                 # Single source of truth (1.4.0)
├── cli.py                                  # Headless CLI: 4-view, import-vox, import-3d, import-slices (--watch), install-sdk, build-csg, refine-ref
├── server.py                               # FastAPI studio backend & REST API (/api/vsvox, /api/import-slices, upload, export, batch, projects)
├── engine/
│   ├── vsvox.py                            # Binary .vsvox (VSVX v1 + TLV ANIM) codec + build_vsvox_manifest (.vsvox.json)
│   ├── slice_importer.py                   # Unified Path A / Aseprite / PNG strip -> .vsvox compiler (Modes A/B/C + --watch)
│   ├── distance_field.py                   # Exact 3D Chebyshev L∞ distance field (0 error vs brute force)
│   ├── materials.py                        # 16-entry MaterialLUT + octahedral 8+8-bit normal encoding
│   ├── csg_voxel.py                        # vscsg/1 parametric CSG + kinematic clips[] compiler, validator & .vsvox encoder
│   ├── inverse_ref.py                      # Grid-Phase scale, thin-safe outline strip, OBB 3D DDA, fitting, de-lighting & critic sheet
│   ├── splitter.py                         # Articulated part splitting + solid-hull direct_contact roof inpainting
│   ├── pipeline.py, vox_importer.py, ...   # 4-view, MagicaVoxel .vox, and 3D .glb voxelization pipelines
│   └── exporter.py                         # Dual Path A + Path B bundle & manifest exporter
├── runtime/
│   ├── path_b_demo.html                    # Interactive Path B WebGL2 150-unit RTS Showcase
│   ├── runtime_demo.html                   # Interactive Path A Canvas2D Sprite-Stack Sandbox
│   ├── voxel_gl_runtime.js                 # WebGL2 Path B engine (Impostor + OBB + Shadows + 9/9 Icons)
│   ├── voxel_atlas_lru.js, vsvox_loader.js # Bucketed Fixed-Tile Slabs LRU + binary .vsvox JS decoder
│   ├── sprite_stack_runtime.js             # Path A Canvas2D runtime
│   └── shaders/                            # GLSL ES 3.00 DDA, Impostor, Shadow, Outline, Bloom, Icon shaders
├── adapters/godot/
│   ├── project.godot                       # Ready-to-open Godot 4.3+/4.4+ Vertical Slice project
│   ├── README_GODOT4.md                    # Bilingual (EN/AR) Godot 4 Path A & Path B integration guide
│   ├── SpriteStack2D.gd, sprite_stack.gdshader # Path A 2D sprite-stack adapter
│   ├── voxel_path_b/                       # Self-contained Drop-In Godot 4.3+ Path B SDK!
│   │   ├── LLM_CONTRACT.md                 # Concise (131 lines) LLM-ready SDK spec & hard invariants
│   │   ├── VoxelViewportRig.gd             # 0-Frame HDR EntityID + Texel-Snapped Sharp-Bilinear + Lockstep Hash + 2x2 QA Sheet + GPU Timing
│   │   ├── VoxelWorldBatch3D.gd            # Hybrid Impostor/OBB/Icon + 18-bit MODEL_MATRIX[2] + 10-bit EntityID + Clips/HipBob/Prewarm/Reload
│   │   ├── VoxelEnvironmentModule.gd       # Optional Living Battlefield: Water 8/9 Refl, Waves, 8x8 Grass, GPU Particles & Lockstep
│   │   ├── VoxelDebrisRig.gd               # Lockstep 6-DOF Detached Turrets + Ref-Counted Wreck Cover + River Splashes
│   │   ├── VoxelRDComputeBaker.gd + rd/    # 7 GLSL 450 Compute Shaders (Impostor, Shadow, 16x16 Tile Compose+ContactAO, Env, Particles, Outline)
│   │   ├── VoxelOutlineCompositor.gd       # 1-DC Depth-Directed 10-bit EntityID CompositorEffect (0 front-unit eating)
│   │   ├── VoxelAtlasLRU.gd, VoxelHandbackController.gd, VsvoxLoader.gd
│   │   ├── HeightMapTerrain.gd, terrain_pixel.gdshader, ChassisSpringODE.gd
│   │   └── *.gdshader                      # Impostor, Ray-March, EntityID, Strategic Icon, Water, Grass, Particle shaders
│   └── vertical_slice/                     # Reference Physical RTS Vertical Slice + 5 .vsvox assets + Gates G1–G14 tests
├── scripts/build_vertical_slice_assets.py  # Reproducible generator for Vertical Slice .vsvox assets
├── docs/
│   ├── AI_MODEL_BUILDER_CONTRACT.md        # Concise (85 lines) LLM contract for vscsg/1 + build-csg / refine-ref
│   ├── VOXEL_ENGINE_DEVELOPMENT_PLAN.md    # Frozen mathematical & hardware architecture specification
│   └── media/                              # README showcase GIFs & screenshots
└── tests/                                  # Python (V1/V2/V8/CLI/SDK/Inverse) & Node.js (V1/V3–V6/4A) suites
```

---

## Versioning Policy

- **`v1.x.y`** — Production Dual-Mode (`Path A + Path B`) releases (`VERSION` is the single source of truth loaded by `engine.APP_VERSION`, `server.py`, and `cli.py`).
- See [adapters/godot/README_GODOT4.md](adapters/godot/README_GODOT4.md), [adapters/godot/voxel_path_b/LLM_CONTRACT.md](adapters/godot/voxel_path_b/LLM_CONTRACT.md), and [docs/AI_MODEL_BUILDER_CONTRACT.md](docs/AI_MODEL_BUILDER_CONTRACT.md) for integration contracts.
