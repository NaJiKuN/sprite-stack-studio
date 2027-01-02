<div align="center">

# VoxelStack Studio

**Zero-Framework 2D Sprite-Stacking, Unified 2D Voxel-Like Engine & True-Voxel 3D RTS Studio**

*Author once in 4-View, `.aseprite`, `.vox`, `.glb`, `vscsg/2`, or `vsply/1` — ship crisp pixel-locked `2D` worlds (`1 DC`, `<= 256 KB` VRAM) or full `6-DOF` Godot 4 RD Compute `3D` RTS battlefields (`CombatDC <= 18`, pure-`int64` Lockstep) with built-in AI Agent Skills.*

[![Version](https://img.shields.io/badge/version-v1.7.1-2ea44f?style=flat-square)](VERSION)
[![Live Demo](https://img.shields.io/badge/Live%20Demo-GitHub%20Pages-ff6b35?style=flat-square)](https://najikun.github.io/sprite-stack-studio/)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue?style=flat-square)](LICENSE)
[![Godot 4.3+ / 4.4+](https://img.shields.io/badge/Godot-4.3%2B%20%2F%204.4%2B-478cbf?style=flat-square)](adapters/godot/README_GODOT4.md)
[![Python 3.10+](https://img.shields.io/badge/Python-3.10%2B%20%286%20deps%29-3776ab?style=flat-square)](requirements.txt)
[![Node.js >= 18](https://img.shields.io/badge/npx%20Skills%20CLI-Node%20%3E%3D%2018%20%280%20deps%29-339933?style=flat-square)](package.json)
[![Gates G1-G36](https://img.shields.io/badge/Godot%20Vulkan%20Gates-G1%E2%80%93G36%20PASS-brightgreen?style=flat-square)](#verification--engineering-benchmarks)

[Live Demo](https://najikun.github.io/sprite-stack-studio/) · [Showcase](#visual-showcase) · [Why VoxelStack](#why-voxelstack-studio) · [Tracks](#choose-your-rendering-track) · [How It Works](#how-it-works) · [Installation](#installation) · [Core Systems](#core-engine-systems) · [AI Agent Skills](#ai-agent-skills-suite) · [Quickstart](#quickstart-playbooks) · [Verification](#verification--engineering-benchmarks) · [Docs](#documentation-map)

<p><strong>Live Interactive Demo (GitHub Pages):</strong> <a href="https://najikun.github.io/sprite-stack-studio/"><strong>najikun.github.io/sprite-stack-studio</strong></a> — self-contained WebGL2 viewer (<code>docs/index.html</code>) opening in live diagonal <code>WIPE</code> mode (<code>FINAL | SPRITE STACK | NORMALS | VOLUME AO</code>) with deterministic <code>D24 Depth-Bucket</code> compositing.</p>

</div>

<br />

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/media/v160_unified_2d_showcase.png" alt="VoxelStack Studio — Unified 2D Voxel-Like Engine (Godot 4.4 Vulkan Gate G29)" width="100%" /><br />
      <sub><strong>Unified 2D Voxel-Like Engine (<code>Path A+</code> + <code>Track B</code>)</strong><br /><code>1 DC</code> terrain · <code>249 KB</code> VRAM · <code>u_point_lights[16]</code> · per-pixel cliff occlusion + <code>X-Ray</code> · <code>360°</code> MultiMesh swarms</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/media/v156_unique_3faction_showcase.png" alt="VoxelStack Studio — Path B Godot 4 Vulkan 3-Faction RTS (Gate G25)" width="100%" /><br />
      <sub><strong>Path B 3D Voxel RTS Engine (Godot 4 RD Compute)</strong><br /><code>30</code> unique 3-faction assets · <code>CombatDC = 6</code> · twin arch bridges · <code>pure-int64</code> Lockstep · <code>0</code> leaked RIDs</sub>
    </td>
  </tr>
</table>

---

## Why VoxelStack Studio?

Building crisp, pixel-aligned 2.5D/3D voxel games and RTS battlefields usually forces painful compromises: draw-call explosions from per-slice sprites, swimming sub-pixel shimmer on rotation, heavy third-party frameworks, or brittle asset pipelines between artists, engines, and AI coding agents.

**VoxelStack Studio** solves the entire loop — from **asset authoring** to **GPU rendering** to **deterministic simulation** — in one portable, minimal-dependency repository:

- **Dual-Mode Rendering from One Source:** Export the same voxel asset to **Path A** (ultra-light 2D sprite-stacking & unified 2D canvas terrain) or **Path B** (compact binary `.vsvox` volumes rendered by 10 GLSL 450 RD Compute shaders with LRU impostors and 6-DOF ray-marching).
- **Zero Engine Lock-In & Drop-In SDK:** Ship directly into any Godot 4.3+/4.4+ project via `cli.py install-sdk`, run in any browser with the zero-framework WebGL2 / Canvas2D runtimes, or share zero-CORS standalone `.html` turntables.
- **Deterministic & Hardware-Budgeted:** Hard-capped draw calls (`1 DC` 2D terrain, `<= 18` 3D combat DCs, `<= 4` strategic zoom DCs), pure-`int64` `Q10` lockstep simulation across `20/60/144 Hz`, and `G1–G36` Godot Vulkan gates with cross-runtime mutation-audited conformance (`conformance_v170.json`, `scripts/mutation_gate_audit.py`).
- **AI-Native by Design (`v1.7.1` AI Singularity):** Ships with a live zero-drift capability registry (`engine/capabilities.py`), a `143`-line frozen SDK contract (`LLM_CONTRACT.md`), closed-loop visual QA (`author-check`, `look-round`, `--biome`, `aesthetic_qa`, `agent_loop`), a zero-dependency pure-stdlib MCP `2024-11-05` server (`scripts/voxelstack_mcp.py`: **`12`** orthogonal tools `<= 14 KiB`, **`13`** static Resources + **`4`** URI Templates, **`7`** Mastery Prompts), **`21`** dynamic `doc-route` topics, and **`7`** progressive-disclosure Agent Skills installable via `npx` (including `npx voxelstack-skills mcp-config`).

---

## Choose Your Rendering Track

| Track | Target Engine / Use Case | Rendering Architecture | Performance & Memory Budget | Starter Template |
| :--- | :--- | :--- | :--- | :--- |
| **Unified 2D Voxel-Like** *(Path A+ / Track A & B)* | Top-down / isometric 2D action, tactics, RPGs, mobile & weak GPUs | `SpriteStack2D` (`SingleQuadFast`), `SpriteStackBatch2D` (`1-DC` swarms), `SpriteStackAngleCache2D`, `TileMapLayer` (`Wang 16`/`Blob 47`), & `VoxelTerrainCanvas2D` (`1 DC` heightfield raymarch + height pyramid) | **`1 DC`** terrain · **`249,418 B <= 256 KB`** VRAM (`129²`) · **`1` SubViewport** for `200+` articulated units · **`+0 DC`** `u_point_lights[16]` | `install-sdk --with-2d-template` (`template_2d/`) |
| **Path B 3D Voxel & RTS** *(Godot 4.3+ RD Compute)* | Full `6-DOF` 3D voxel RTS, destruction, layered bridges, water reflections & large battles | Binary `.vsvox` (`VSVX v1 + TLV ANIM`) · `10` GLSL 450 RD shaders · Bucketed `2048²` LRU Impostor Atlas (`CNS-384`, `OPRT-8`, `IHES`) + `3D DDA` OBB + `4:1` Clipmap terrain | **`CombatDC <= 18`** · **`9/9` Zoom `<= 4` DCs** (`462+` units) · **`Shadow SB <= 13/16`** · **`0` leaked RIDs** · `SSIM >= 0.992` | `install-sdk --with-template` (`rts_template/`) |
| **Web Studio & Standalone HTML** *(WebGL2 / Canvas2D)* | Live authoring, sculpt editing, browser games, zero-CORS offline HTML sharing | Portable FastAPI `/api/v2/*` Studio + `track_b_editor_gl.js` (`7`-texture GLSL ES 3.00) + `voxel_gl_runtime.js` + Span-RLE zero-WebGL Canvas2D HTML viewer | **`0` JS frameworks** · **`< 45 KB`** standalone Canvas2D HTML · **`16 MiB`** streaming API limits | `./start.sh` (`http://127.0.0.1:8000`) |

---

## How It Works

```mermaid
flowchart LR
    subgraph A["1. Authoring Inputs"]
        A1["4-View Sheets\nTOP|SIDE|FRONT|BACK"]
        A2["Native .aseprite\n& Slice Strips (--watch)"]
        A3["MagicaVoxel .vox\n& Sculta 3D .glb"]
        A4["Declarative DSLs\nvscsg/2 · vsply/1 · Ref PNG"]
    end

    subgraph B["2. Pure-Python Compiler & QA (cli.py / FastAPI v2)"]
        B1["Voxelization & ST-AN Normals\nExact Chebyshev L∞ DF · 16-Entry MaterialLUT"]
        B2["Closed-Loop Verification\nauthor-check · look-round · validate-asset"]
        B3["World & Army Builders\nvsmap/1 (Q22.10) · vsroster/1 (Dual-Atlas LRU)"]
    end

    subgraph C["3. Portable Formats"]
        C1["Path A Atlases\n4-Map Dedup · Scale2x · TileSet"]
        C2["Path B .vsvox\nVSVX v1 + TLV ANIM"]
        C3["Scene & Map Data\nvst2d/1 · vsmap/1 · vsfactions/1"]
    end

    subgraph D["4. Target Runtimes"]
        D1["Godot 4.4 Unified 2D\nVoxelTerrainCanvas2D + SpriteStackBatch2D"]
        D2["Godot 4.3+ Path B 3D & RTS\n10 RD Compute Shaders + int64 Lockstep"]
        D3["WebGL2 Studio & HTML5\ntrack_b_editor_gl.js · Single-File Viewer"]
    end

    A1 & A2 & A3 & A4 --> B1 --> B2
    B2 --> C1 & C2
    B3 --> C3
    C1 & C3 --> D1
    C2 & C3 --> D2
    C1 & C2 & C3 --> D3
```

1. **Author** models from pixel-art sheets, native `.aseprite` files, MagicaVoxel `.vox`, 3D `.glb`, single reference images, or compact JSON specs (`vscsg/2` CSG + `smooth_blend` + `kitbash_*` macros, or `vsply/1` slice stacks).
2. **Compile & Audit** deterministically in Python (`NumPy + Pillow`): compute `ST-AN` anisotropic normals (`0.0000°` flat cube error), exact Chebyshev $L_\infty$ distance fields, `16`-entry PBR material IDs, and pass automated `author-check` / `validate-asset` / `validate-map` / `build-roster` gates.
3. **Export** lean, versioned binary or JSON artifacts (`.vsvox`, deduplicated `Path A` sprite-stack atlases, Godot 4.4 `TileSet`/`TileMapLayer`, `vst2d/1` 2D scene states, `vsmap/1` maps, or single-file `.html` viewers).
4. **Render & Simulate** inside Godot 4 (`template_2d/` or `rts_template/`), the live WebGL2 Studio, or your own custom game project with zero engine forks.

---

## Installation

### 1. Portable Web Studio & Python CLI (`6` Dependencies Only)

**Prerequisites:** Python `3.10+` *(optional: Godot `4.3+` / `4.4+` for native runtimes, Node.js `>= 18` for JS tests & skills CLI)*.

```bash
git clone https://github.com/NaJiKuN/sprite-stack-studio.git
cd sprite-stack-studio

# Install the 6 lean Python dependencies (fastapi, uvicorn, python-multipart, numpy, pillow, trimesh)
python3 -m pip install -r requirements.txt

# Launch the Web Studio (4-View Inspector, CSG/Ref Lab, Track B WebGL2 Terrain Editor, REST API v2)
./start.sh
# Windows: start.bat
# Direct:  python3 -m uvicorn server:app --host 127.0.0.1 --port 8000
```

Open **`http://127.0.0.1:8000`** for the interactive Studio, **`/runtime/path_b_demo.html`** for the 150-unit WebGL2 showcase, or **`/runtime/runtime_demo.html`** for the Canvas2D sandbox.

### 2. Godot 4.3+ / 4.4+ Drop-In SDK & Playable Starter Templates

Install directly into any existing or new Godot 4 game project (zero `res://` path assumptions inside `voxel_path_b/`):

```bash
# Core Path B 3D SDK (addons/voxel_path_b/) + isolated Path A / 2D Engine trio (addons/sprite_stack_2d/)
python3 cli.py install-sdk --out /path/to/your_game/addons/voxel_path_b

# + Playable Unified 2D Starter Scene (template_2d/Game2DStarterScene.tscn + 3 pre-baked Path A assets)
python3 cli.py install-sdk --out /path/to/your_game/addons/voxel_path_b --with-2d-template

# + Cloneable 3-Faction Pure-int64 RTS Starter (rts_template/RtsStarterScene.tscn + RtsMatchLobbyScene.tscn)
python3 cli.py install-sdk --out /path/to/your_game/addons/voxel_path_b --with-template
```

> Pass `--clean` on upgrades to refresh SDK and template assets deterministically.

### 3. AI Agent Skills Suite & MCP Setup (`npx` & Claude Code Marketplace — `0` Deps)

Equip Antigravity, Claude Code, Cursor, Codex, Windsurf, Copilot, Cline, or OpenCode with VoxelStack Studio's `7` orthogonal skills and pure-stdlib MCP server:

```bash
# Claude Code Plugin Marketplace (.claude-plugin/marketplace.json)
/plugin marketplace add NaJiKuN/sprite-stack-studio
/plugin install voxelstack-skills

# Agent Skills Open Standard (works immediately from GitHub)
npx skills add NaJiKuN/sprite-stack-studio

# Built-in zero-dependency installer & MCP config generator (Node.js >= 18)
npx github:NaJiKuN/sprite-stack-studio list
npx github:NaJiKuN/sprite-stack-studio install --agent antigravity --scope project
npx github:NaJiKuN/sprite-stack-studio mcp-config --client antigravity --repo /path/to/sprite-stack-studio --write
npx github:NaJiKuN/sprite-stack-studio capabilities --json
npx github:NaJiKuN/sprite-stack-studio doctor
```

> **Inside this repository:** `.agents/skills.json` already enables automatic Antigravity skill discovery directly from `skills/` with zero file duplication.

---

## Core Engine Systems

### 1. Asset Authoring & Bidirectional Pipelines
- **Multi-Source Ingestion:** 4-view orthographic sheets (`TOP | SIDE | FRONT | BACK`), lossless bidirectional native **`.aseprite`** (`cli.py export-aseprite` ↔ `cli.py import-slices --watch`, preserving `32-bit RGBA` & `8-bit Indexed`, `@meta`, `@material`, `Linked Cels`, and Frame-`0` `0x2018` tags), **MagicaVoxel `.vox`**, **Sculta `.glb`**, and single-image `360°` inverse reconstruction (`refine-ref`).
- **Declarative Agent-Friendly DSLs:**
  - **`vscsg/2` (`build-csg`):** Analytical SDF primitives (`box`, `chamfer_box`, `wedge`, `cylinder`, `tube`, `capsule`, `polygon_extrude`, `sphere`, `ellipsoid`, `voxel_list`), recursive `smooth_blend`, `5` `BODY_PLANS`, `6` `kitbash_*` macros, articulated `clips[]` skeletons, and `16`-entry `MaterialLUT`.
  - **`vsply/1` (`build-ply`):** Pure-NumPy zero-`eval` slice compiler (`ascii_grid`, `extrude`, `taper`, `chamfer`, `loft`, `cut`, `engrave`, `anchor_pins`, `solid_interior`).
- **Surface Craft, Blender Bridge & Automated QA (`v1.6.2`):**
  - `ST-AN` structure-tensor anisotropic normals (`0.0000°` flat cube error, `0` zebra striping on `2:1` slopes), exact `3D` Chebyshev $L_\infty$ distance fields, and opt-in convex-staircase AO guard `compute_voxel_ao(..., tangent_plane_guard=True)`.
  - **Blender `.vsvox` / Path A Bridge (`adapters/blender/export_vsvox_from_blender.py`):** Mesh-to-voxel export reusing `mesh_voxelizer` with smallest-island surface coloring, hierarchy/sockets/clips, and optional Path A export.
  - **G5 Multi-Cue Visual Diff (`cli.py look-round --ref`, `author-check --ref`):** Structural rig audits, `Look-Round` 6-pass angle audits (`28°` / `42.8°`), `author-check` (`<= 40`-line JSON), role-budget `validate-asset`, plus Internal Sobel F1 + HSV color bands + convex hull IoU (`multi_cue_diff.json`).
- **Infantry Rig, `2-Bone Analytic IK` & Safe AST Clips (`v1.6.3`, `engine/rig_kinematics.py`, `engine/csg_voxel.py`):** Hierarchical `bones` (`parent`, `pivot`, `inherit_rot`, auto `_l`/`_r` mirror), length-clamped `2-Bone Analytic IK` (`start`/`target`/`lengths`/`pole`/`joint`/`end`), zero-`eval` `ast.parse` cyclic `channels` + Pose-to-Pose `keys[]` (`tween`, `ease`, `duration_ms`, `events`), and `snap_voxel_bob: true`.
- **Organic SDF Primitives & `<= 80`-Line Infantry Kits (`v1.6.3`, `engine/spec_kits.py`):** `revolve` (`angle_range`), tapered `spline_tube`, `shell`, `chamfer`/`groove` `smooth_blend`, plus `extends`/`remove`/`use` with `infantry_humanoid` (`6` clips) and `6` modular infantry kits (`sculpted_head`, `combat_helmet`, `assault_rifle`, `shoulder_pauldron`, `tactical_cloak`, `field_backpack`).
- **Infantry Motion QA & LLM Iteration Flags (`v1.6.3`, `engine/motion_qa.py`):** `ground_speed` (`vox_per_s`, `px_per_s`, `uneven`), A-B-A `boil` (excluding `emissive`), `review.keep` + `hidden` occlusion audit, Aseprite JSON/`.tres`/sidecar `events` + `durations_ms` in `export-spritesheet`, and `--arcs`, `--focus`, `--changes` on `look-round` / `author-check`.
- **Morphology Templates, Bone+Part Clearance QA & Axis-Only Orientation Review (`v1.6.7`, `engine/spec_kits.py`, `engine/motion_qa.py`, `engine/mesh_voxelizer.py`):** `5` parametric non-humanoid `BUILTIN_TEMPLATES` (`quadruped_walker_rig`, `hexapod_crawler_rig`, `winged_flyer_rig`, `axial_serpent_rig`, `mechanical_turret_rig` via `"extends"` + `"defaults"`/`"with"`), `audit_limb_clearance()` covering multi-part & `smooth_blend` bone pairs (`LIMB_SELF_INTERSECTION` / `LIMB_TIGHT_CLEARANCE`), `8` chirality-clean `mesh_voxelizer` presets (`import-3d --axis-convention --orientation-sheet --category`), and 5-view axis-only orientation sheets (`canonical_voxel_front: "+Y"`, zero `"Front"`/`"Back"`, `look-round --orientation-review --category`).

### 2. Unified 2D Voxel-Like Engine (`Path A+ / Turbo` + `Track A` & `Track B`)
- **High-Throughput 2D Units (`addons/sprite_stack_2d/`):**
  - `SpriteStack2D` + `sprite_stack_fast.gdshader` (`SingleQuadFast` dual-material `blend_disabled`, `12-bit RGBA32F` `slice_lut_tex` + `Z-Run Skip`, `4`-map deduplicated atlases with `z_remap_lut` + lossless `attach_z_phys` round-trips, `pusher_cutout`, `ghost_opacity`, `emissive_blink`, `palette_row` swap, `apply_velocity_tilt()`, `trigger_slice_build()`, and `Billboard-at-Socket` decals).
  - `SpriteStackBatch2D` (`200+` articulated units in `1` `SubViewport` + `1-DC` `360°` `MultiMesh` swarms via `sync_batch_2d()` and `free_pool` reuse) and lazy quantized-yaw `SpriteStackAngleCache2D` (`0` extra SubViewports).
  - **Analytical Inverse Deformation & Secondary Motion (`v1.6.2`, `SpriteStack2D.gd` / `sprite_stack_fast.gdshader`):** Closed-form shear/twist/squash/wave with expanded slice sweep (`deform_squash_z > 1.0`), `SpringVec3` auto-sleeping spring physics (`ceil(dt * 240)` substeps), and opt-in `curved_soft_ink` & `form_preserving_emissive`.
  - **6-Layer Pixel Water, Buoyancy, `mirror_z` Reflections & Turning Wakes (`v1.6.4`, `VoxelTerrainCanvas2D.gd` / `SpriteStack2D.gd` / `template_2d/`):** Opt-in 6-layer pixel water (`water_enhanced`, `water_layers_mask`, `water_quantize_levels`, 3-harmonic wave sampler, optional `vst2d/1` `"water"` section), 4-point `BuoyancyBody2D` (`+0 DC` analytical shear/squash), wet-clipped inverted `mirror_z` reflections (`0` dry-land leak), lazy `128×8 RGBA16F` (`8,192 B` active / `0 B` idle) curved turning wakes, and amphibious `tank_1` / `patrol_0` + `[V] Water FX` in `template_2d/` *(MIT-inspired clean reimplementation of `dominonotesexpert/pixel-summer-harbor` and `Cozywater 0.3.3` `floater.ts`/`wakeState.ts`)*.
  - **Unified Air Field, Interactive Grass, Flexible Swarms & Coupled Rotorcraft (`v1.6.5`, `VoxelTerrainCanvas2D.gd` / `SpriteStackBatch2D.gd` / `SpriteStack2D.gd` / `template_2d/`):** Uniform-only air field (`0 B` extra VRAM, `+0 DC`, `4` ranked rotors with ground-effect & hub singularity guards, `8` expanding blast shockwaves, optional `vst2d/1` `"foliage"`), interactive pixel grass + `tread_tex` crushing, GPU `MultiMesh` flexible tree swarms (`bit 2`, `max_bend_px` quad padding, lockstep main/shadow bend), `FlexiblePropBody2D`, `RotorcraftBody2D` + `audit_kinematics`, ramp-quantized `_fx_rid` dust/shockwave rings, and `[G] Wind/Grass` / `[H] Rotor Hover` in `template_2d/` *(MIT-inspired clean reimplementation of `danielwh2/ply2d`: `stepFlexibleProps`, `stepRotorcraftCoupled`, `auditKinematics`, `FxBuffer`)*.
  - **Universal 2D Motion, Mechanical, Building & Environment Library (`v1.6.6`, `SpriteStackMotion2D.gd` / `SpriteStack2D.gd` / `SpriteStackBatch2D.gd` / `template_2d/`):** Pure-math `11`-group / `15`-class motion library unified on `+X` forward (`SecondOrderScalar/Vec2`, `ChassisBody2D` closed-form ODE & Lyapunov sleep, unwrapped `±180°` `TurretController2D`, zero-slip `DistanceGait2D` using baked Path A `ground_speed`, distance-triggered `2/4/6/8`-leg `ProceduralWalker2D`, `FixedWingBody2D`, `RotorBlurState`, `HoverFloat2D`, dual-topology `ChainBody2D`, `BallisticHopBody2D` + debris tumble, `SignalBeacon2D`, `OrganicWave2D`, `OrbitPath2D`, and state-driven `Actuator2D`), 5-channel World-Space Pose Layer Stack (`360°` live `R(view_yaw)` orbit invariance & `pixel_snap_motion`), 80% gyro turret zero-gap ring continuity (`part_deform_scale` + `part_deform_base_offset_xy`), standalone `altitude_vox` lift + shadow separation, static `"piston"` envelope & `"scan_pause"`, `trigger_building_collapse()`, zero-uniform `flutter = 0.0` grass brush parting (`u_rotor_rad_ge_ph.w`, `+0 B` VRAM), Nothke `rotor_blur` / `signal_arc` / `contrail` pixel FX, and opt-in **`[B] Beacon/Jet`** demo in `template_2d/` *(MIT-attributed clean reimplementation; `0` new JS files)*.
  - **Declarative Pixel VFX (`vsvfx/1`), PixelFX Craft & Agent Playtest Contract (`v1.6.7` / `v1.6.8`, `SpriteStackVfx2D.gd` / `SpriteStack2D.gd` / `VoxelTerrainCanvas2D.gd` / `template_2d/`):** Zero-VRAM declarative effect trees (`25` `VFX_RAMPS` + integer half-up `fit_ramp()`, `6` core + `18` extended = **`24` presets**: `9` loops + `9` one-shots, bit-exact 16-bit `_mul32`, embedded `144`-stop Oklab lock, explicit `degraded`/`schema_notes`, `author-check --vfx-frames --gif` with advisory `64 px` `visual_qa` & pure-Pillow `FASTOCTREE` GIF, and transparent straight-alpha RGBA `export-spritesheet <.vsvfx.json>`), dual-layer behind-ink additive glow (`_fx_glow_rid` `draw_index = -10` + `_fx_under_glow_rid` `draw_index = 90` with instance `_fx_glow_mat`), pre-dither exterior `Bayer 4×4` (`MAX_BAYER_RECTS_PER_UNIT = 2048`), `6` ease curves, anti-blink `loop: true` + pure-float64 `loop_noise` + `stop_vfx_tree()`, `act` choreography (superseding `game_feel`, hard-rejected with `loop: true`, zero-lag hitstop), `NEAREST` `CanvasTexture` `SpriteFrames`, dual-shader 2-frame hit-flash (`step_fx_and_hit_state()`), dry-only `stamp_scorch_mark()` (`+0 B` VRAM), integer-`pixel_scale`-snapped `Game2DCameraRig.add_trauma_kick()`, `[K] VFX`, and hardened `vsplaytest/1` (`get_test_state`, `apply_test_state` incl. `"stop_vfx"`, `run_playtest_scenario`, `fail > needs_review > pass`) *(clean-room, zero-dep Apache-2.0 inspiration credit: `OpenDCAI/GameFactory-3A`; MIT inspiration credit: `patch-gg/pixelfx`)*.
  - **Classic Tactile Mastery (`v1.7.0`, `C1–C4`):** Symmetric 4-pass quarter-pixel `2x` HD voxel baking (`export-spritesheet --hd-subpixel-2x`, `export-path-a --hd-subpixel-2x`, `IoU = 1.0000`, `0` off-palette), 4-mode `PixelPresenter2D` (`nearest`, `sharp_bilinear`, `integer`, `crt_subtle` via `pixel_presenter_2d.gdshader` & `export-single-html --presenter` with exact `screen_to_game_px()` inverse), unified `+0 DC / 0 B VRAM` searchlights (`u_searchlights[4]`), FoW-safe tactical waves (`u_tactical_waves[4]` sonic refraction & laser beams), chroma-preserving `vpl_light_steps`, full ground-plane `clip_z_offset` pipeline, 3 specialized locomotion classes (`SubterraneanBurrow2D`, `JumpjetBody2D`, `LocomotionOverrideStack2D`), and non-invasive hex-safe lockstep forensics (`RtsSyncForensics.gd` & `scripts/lockstep_forensics.py`, `0 B` diff on `rts_template/*`) — clean-room MIT attribution (`sp00nznet/tiberiansun-recomp`).
  - Pure-NumPy **`Scale2x` (EPX)** multi-size exports (`--scale2x-sizes`) and universal `16`-direction Godot 4.4 `CanvasTexture` spritesheets (`export-spritesheet`).
- **2D Voxel Terrain (`Track A` & `Track B`):**
  - **Track A (`export-tileset` / `export-map-2d`):** Voxel-baked `Wang 16` / `Blob 47` Godot 4.4 `TileSet` + stacked `TileMapLayer` scenes (`Diffuse`, `Normal`, `Depth`, `AO`, physics & navigation layers) across `5` biomes.
  - **Track B (`VoxelTerrainCanvas2D` + `export-terrain-2d`):** Live `360°` heightfield ray-marching in **`1 DC`** with a 2-level conservative height pyramid (`FixAABB + Analytical 2D Grid DDA`, **`249,418 B <= 256 KB`** VRAM on `129×129`), shared **`u_point_lights[16]`** (`+0 DC`), per-pixel cliff occlusion + `X-Ray` (`tag_byte = 4`), terrain-conforming shadows, hybrid tactical overlays (`fow_tex`, 2-bit `256²` `tread_tex`, `u_tactical_rings[16]`), live `carve_crater()` river flooding, portable **`vst2d/1`** save/load state, and playable **`template_2d/`**.

### 3. Path B 3D Voxel Runtime (`Godot 4.3+ RD Compute` & `WebGL2`)
- **Compact Binary Format (`.vsvox` `VSVX v1 + TLV`):** Stores `RG8`/`RGBA8` `Grid3D`, `SkinTable`, exact Chebyshev DF, and optional Z-stacked `"ANIM"` clips (`128×128×96` building loads in `< 6 ms`).
- **Hybrid Impostor / Ray-March Pipeline (`10` GLSL 450 RD Shaders):**
  - Bucketed `2048²` LRU Impostor Atlas (`32–256 px` tiers, atomic Super-Block recycling) with `CNS-384` sub-facing relighting, **`OPRT-8`** (`±8°` rigid-tilt units stay `100% IMPOSTOR` in `1 DC`), `16`-facing **`IHES`** elastic bending trees, convex **`GW-MBG`** bevel catchlights, and `MDF-HCR` 4-step Chebyshev chromatic radiosity.
  - Seamless handback to single-axis `3D DDA` OBB ray-marching for extreme `6-DOF` pitch/roll, articulated hierarchies (`hull -> turret -> gun`), closed-form `ChassisSpringODE`, recoil, and live 3D sockets.
- **Lighting, Shadows, Post-FX & Living Battlefield:**
  - Linear `Oklab ΔL=0` hue-shifted pixel shading, `#1` Metallic/Fresnel, `STAM` foliage translucency, signed-`R8` `SHAC` + integer-step `CH-BPP` soft penumbras, `32` PointLights (`<= 8` `2D-DDA` shadowed Hero lights), single-pass `POST_OPAQUE` (`OS-HAO` + `OSCS` + `OPED` + `#4B Valley Mist` + `13-bit` Depth-Guarded Outlines), and odd-exact `textureGather` Bilateral Bloom.
  - `4:1` 2-Tier Concentric Clipmap (`4096²` maps), `8/9` upside-down water reflections + `6-FPS` caustics, Velocity-Verlet waves, `8×8` grass, `2,048` GPU particles, Copy-on-First-Carve voxel destruction + `< 1.1 ms` `Brick-Graph BFS` structural collapse, `6-DOF` flying turrets, `VoxelVfxDirector` (`<= 2` DCs), split-center `add_camera_trauma()`, and `9/9` Strategic Zoom Icon Melt (`<= 4` DCs).

### 4. Deterministic Multi-Faction RTS Core (`Pure int64 Q10` Lockstep)
- **Maps & Rosters:** Deterministic `Q22.10` multi-biome symmetric maps (`vsmap/1`, `5` biomes, `2–8` players, pier-abutted twin overpass bridges) and incremental `SHA-256` `130+`-asset match-partitioned faction rosters (`vsroster/1`, `<= 64` Impostor SB / `<= 16` Shadow SB, `0 B` VRAM for non-participating factions).
- **Zero-Float Spatial & Combat Simulation (`rts_template/`):**
  - `SP-RFF + Q10-FIM` acute-triangle Eikonal flow fields (`0.83%` anisotropy, exact `D4 = 0` symmetry), `Q10-VFC` TTC crowd steering + `32`-vox Zipper-Merge bridges, `Q10-ACL` counter-flow lanes, maphack-proof `3D` Shadowcasting FOW, `Q10-CBO` confined blast waveguides, and `Q10-VSC` volumetric shadow concealment.
  - `3` asymmetric factions (`vanguard`, `synapse`, `nomad` — `30` unique assets across Tier `1–3`, power grid, artillery/AA-homing ballistics, tactical abilities), `RtsSkirmishAI`, procedural `RtsAudioBus`, `RtsAtmosphereDirector` (5-biome pixel weather & soil-coupled dust), `RtsMatchLobby` replay browser, bit-exact `.vsrj` / `VSRS v2` replays & snapshots, and headless `cli.py sim-probe`.

### 5. Web Studio, `REST API v2` & Standalone Viewers
- **Modular FastAPI `/api/v2/*`:** `20` documented endpoints across `csg_ref.py`, `maps_roster.py`, and `spritesheet.py`, guarded by `16 MiB` streaming body limits (`413`) and strict path-traversal rejection.
- **Live WebGL2 Track B Scene Editor & Studio UI (`track_b_editor_gl.js`, `sw.js v287`):** Topbar workspace switcher (`Craft`, `World & Track B`, `Export & QA`), Unified Telemetry Bar, `Ctrl+K` Command Palette, light/dark `data-theme`, client-side `vssyncforensics/1` Lockstep Diff Viewer, 7-texture GLSL ES 3.00 mirror of `VoxelTerrainCanvas2D` with sculpt brushes, `20`-step `Undo/Redo`, Water Lab, Foliage & Air Lab, Tactical Lab (`u_searchlights[4]`, `vpl_light_steps`, `WAVE_SONIC`/`WAVE_LASER`), `vsvfx/1` PixelFX runtime, and one-click `.zip` export.
- **Zero-CORS Standalone HTML Viewers & WebGL2 `v1.6.2` Modes (`voxel_gl_runtime.js` / `export-single-html --view-mode`):** Ship self-contained offline viewers in **WebGL2** (`--mode webgl2`, 5-Mood FX Lab) or **Zero-WebGL Span-RLE Canvas2D** (`--mode canvas2d`, `< 45 KB`), featuring draw-order-invariant **`D24 Depth-Bucket`** (`G4` compositing), **`SPRITE STACK` 6-DOF slice-card mode**, live diagonal **`WIPE`** (`FINAL | SPRITE STACK | NORMALS | VOLUME AO`), and **`window.VoxelViewer.setViewMode(...)`**. Try the live build at [najikun.github.io/sprite-stack-studio](https://najikun.github.io/sprite-stack-studio/).

---

## Visual Showcase

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/media/demo_turntable_modes.gif" alt="360-degree Sprite-Stack Turntable, PBR Maps and Exploded Z-Slices" width="100%" /><br />
      <sub><strong>360° Turntable · Shaded / Normal / Emissive · Exploded Z-Slices</strong></sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/media/demo_rts_runtime.gif" alt="Standalone RTS Runtime Sandbox — Hybrid Sorting, Recoil and Re-stack" width="100%" /><br />
      <sub><strong>Standalone RTS Runtime · Hybrid Sorting · Recoil · Re-stack</strong></sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="docs/media/v157_atmosphere_vfx_showcase.png" alt="Interactive Dust, Pixel Weather, Valley Mist and Shadowed 2D-DDA Combat Lights" width="100%" /><br />
      <sub><strong>Interactive Dust, Pixel Sandstorm &amp; <code>2D-DDA</code> Combat Lights</strong> (<code>desert_canyon</code>)</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/media/v155_path_a_plus_showcase.png" alt="Path A+ 2D Engine Showcase — Velocity Tilt, Ghost/Cutout, Palette Swap, Angle Cache & Scale2x" width="100%" /><br />
      <sub><strong><code>Path A+</code> 2D Kinetics, <code>AngleCache</code> &amp; Pure-NumPy <code>Scale2x</code></strong> (<code>Gate G24</code>)</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="docs/media/v150_destruction_bridge_lights.png" alt="Real-Time Voxel Destruction, Layered Bridges and Under-Bridge Hero PointLights" width="100%" /><br />
      <sub><strong>Real-Time Voxel Destruction, Bridges &amp; Under-Arch Hero Lights</strong></sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/media/studio_desktop_overview.png" alt="VoxelStack Studio Desktop Web UI" width="100%" /><br />
      <sub><strong>Portable Web Studio</strong> — 4-View Inspector, Z-Slice Touch-Up &amp; Live Viewport</sub>
    </td>
  </tr>
</table>

> Browse all `18+` live Vulkan, `462`-unit swarm, `2×2` AI diagnostic, and filmstrip captures in [docs/ENGINE_REFERENCE.md](docs/ENGINE_REFERENCE.md).

---

## Quickstart Playbooks

### 1. Author, Audit & Export a Voxel Asset (`vsply/1` / `vscsg/2` -> `Path A` + HTML)

```bash
# Inspect machine-readable vsply/1 schema, compile a slice spec, and run closed-loop LLM QA
python3 cli.py doc-route ply --schema-json
python3 cli.py build-ply my_tower.json --out ./exports/my_tower --json
python3 cli.py author-check my_tower.json --out ./exports/my_tower_qa --role building

# Export deduplicated Path A atlases (+ Scale2x) & a zero-WebGL standalone HTML turntable
python3 cli.py export-path-a ./exports/my_tower/my_tower.vsvox --out ./exports/path_a --scale2x-sizes 1.5,2.0
python3 cli.py export-single-html ./exports/my_tower/my_tower.vsvox --out ./exports/my_tower.html --mode canvas2d --steps 36
```

### 2. Generate a Map & Export a Playable Unified 2D Scene (`Track A` & `Track B`)

```bash
# Generate and validate a deterministic symmetric vsmap/1 map
python3 cli.py generate-map --biome temperate --players 4 --seed 42 --out ./maps/valley.vsmap.json
python3 cli.py validate-map ./maps/valley.vsmap.json --json

# Export Track A (Godot 4.4 Wang 16 / Blob 47 TileMapLayer) OR Track B (1-DC VoxelTerrainCanvas2D bundle)
python3 cli.py export-map-2d ./maps/valley.vsmap.json --out ./exports/valley_tilemap --mode blob47 --elev-deg 42.8
python3 cli.py export-terrain-2d ./maps/valley.vsmap.json --out ./exports/valley_canvas2d --yaw-deg 45 --pitch-deg 42.8
```

### 3. Run a Deterministic 3-Faction RTS Skirmish & Validate a Roster

```bash
# Headless pure-int64 3-FFA skirmish probe (bit-identical lockstep_hash across repeated runs)
python3 cli.py sim-probe --factions vanguard,synapse,nomad --ticks 120 --json

# Build and audit a multi-faction roster against Dual-Atlas LRU budgets (<= 64 Imp SB, <= 16 Shd SB)
python3 cli.py build-roster faction_roster.json --out ./exports/roster_v1 --json
```

### 4. Minimal Godot 4 `Path B` Runtime Integration

```gdscript
# Drop-In SDK at addons/voxel_path_b/ — read addons/voxel_path_b/LLM_CONTRACT.md first
var rig := VoxelViewportRig.new()
add_child(rig)
rig.setup_scene({"resolution": Vector2i(480, 270), "sun_az_deg": 135.0, "sun_el_deg": 42.0})
rig.register_asset("grizzly_v2", "res://assets/grizzly_v2.vsvox")

var tank := {"id": "tank_01", "asset_id": "grizzly_v2", "pos_vs": Vector3(0.0, 0.0, 0.0), "yaw_rad": 0.6}
rig.render_frame([tank], {"sun_az_deg": 135.0, "sun_el_deg": 42.0}, delta)
```

---

## AI Agent Skills Suite & MCP Trinity

VoxelStack Studio ships **`7`** self-contained, progressive-disclosure Agent Skills (`<= 140` lines per `SKILL.md`, **`18`** focused 4-Layer Mastery `references/*.md` cards `<= 220` lines each, strict intra-skill links, and dual **Studio Repo** vs **Exported Godot Project** context separation):

| Skill | Focus & Trigger Scope | References |
| :--- | :--- | :--- |
| [`voxelstack-studio`](skills/voxelstack-studio/SKILL.md) | Onboarding, 7-skill track router, `22` CLI subcommands, `21` `doc-route` topics, `G1–G36` gates | `cli_command_map.md`, `verification_gates.md` |
| [`voxelstack-sprite-stacking`](skills/voxelstack-sprite-stacking/SKILL.md) | `vscsg/2` (`13` ops), `vsply/1` (`7` ops), `author-check`, `aesthetic_qa`, `2x HD`, `PixelPresenter2D`, `.aseprite` | `vscsg2_reference.md`, `vsply1_reference.md`, `author_check_gates.md` |
| [`voxelstack-2d-engine`](skills/voxelstack-2d-engine/SKILL.md) | `VoxelTerrainCanvas2D`, `SpriteStack2D`, `SpriteStackBatch2D`, `SpriteStackAngleCache2D`, `PixelPresenter2D`, `vst2d/1`, `template_2d/` | `terrain_canvas2d_api.md`, `sprite_stack_and_batch_api.md`, `presenter_and_template2d.md`, `vst2d_and_export.md` |
| [`voxelstack-vfx-motion-tactical`](skills/voxelstack-vfx-motion-tactical/SKILL.md) | `vsvfx/1` (`24` presets, `25` ramps), `SpriteStackMotion2D` (`18` classes), Water/Foliage/Searchlights/VPL/Waves & `6` Composability Recipes | `pixelfx_vsvfx1_mastery.md`, `motion_primitives_mastery.md`, `tactical_env_composability.md` |
| [`voxelstack-godot-path-b`](skills/voxelstack-godot-path-b/SKILL.md) | `VoxelViewportRig`, `VoxelWorldBatch3D`, `HeightMapTerrain`, `VoxelVfxDirector`, `rts_template/`, `.vsrj`/`VSRS v2`, `RtsSyncForensics` | `path_b_runtime_and_vfx.md`, `rts_lockstep_and_factions.md` |
| [`voxelstack-maps-rosters-web`](skills/voxelstack-maps-rosters-web/SKILL.md) | `vsmap/1`, `vsroster/1`, `/api/v2/*` (`20` routes), `track_b_editor_gl.js` (`v287`), Tactical Lab, Forensics Diff & `window.VoxelViewer` | `rest_api_v2.md`, `maps_rosters_webgl2.md` |
| [`voxelstack-ai-craft-mcp`](skills/voxelstack-ai-craft-mcp/SKILL.md) | Pure-stdlib MCP `2024-11-05` (`12` tools, `13+4` Resources, `7` Prompts), `studio_introspect`, `22` repair codes & Anti-Goodhart loop | `mcp_trinity_reference.md`, `diagnostic_repair_cookbook.md` |

- **Supported Agents (`8` + `all`):** `antigravity` *(default)*, `claude`, `cursor`, `codex`, `windsurf`, `copilot`, `cline`, `opencode` — across `--scope project` and `--scope global`, `--mode copy` and `--mode symlink`.
- **Installer & MCP Guards (`bin/voxelstack-skills.mjs` & `.claude-plugin/`):** `list`, `install`, `uninstall`, `doctor`, `mcp-config`, `capabilities` with zero external deps; blocks `--mode symlink` and `--repo` from ephemeral `_npx` caches; detects broken symlinks via `lstatSync`; merges `.voxelstack-skills-manifest.json` & MCP configs safely; ships zero-duplication Claude Code Marketplace manifests.
- **CLI & REST Discovery:** `python3 cli.py doc-route skills --schema-json` · `python3 cli.py doc-route capabilities --schema-json` · `GET /api/v2/doc-route/{topic}` (`21` topics).

---

## Verification & Engineering Benchmarks

| Metric / Gate | Enforced Bar | Measured (`v1.7.1`) |
| :--- | :---: | :---: |
| Python Unit, API, Pipeline, Anti-Drift & Singularity Suites | `0` failures · `0 ResourceWarning` | **`381 / 381` PASS** |
| Node.js Math, WebGL2, Water, Foliage, Motion, VFX, UI & Skills/MCP CLI (`node --test`) | `0` failures · `0` external deps | **`82 / 82` PASS** |
| Frontend & Runtime JS Syntax + `sw.js` Cache | `22/22` `node --check` · `32` `SHELL_URLS` | **`22 / 22` PASS** (`voxelstack-shell-v287`) |
| MCP `2024-11-05` Capability Surface (`scripts/voxelstack_mcp.py`) | `12` tools `<= 14 KiB` · `13+4` Resources · `7` Prompts | **`12` tools (`12,311 B`)** · **`13+4` Resources** · **`7` Prompts** |
| Godot 4.4.1 Modular Gates (`G1–G36`, Headless + Live Vulkan) | `10/10` RD GLSL 450 · `0` leaked RIDs | **PASS** (`orphans_delta = 0`) |
| Path B 3D RTS Draw Calls & Shadow Atlas Budget | `CombatDC <= 18` · `9/9 <= 4` · `ShdSB <= 13/16` | **`CombatDC = 6–14`** · **`9/9 = 3`** · **`ShdSB = 4/16`** |
| Unified 2D Terrain (`Track B`, `129×129`, Height Pyramid) | `1 DC` · `<= 262,144 B` (`256 KB`) VRAM | **`1 DC`** · **`249,418 B`** · **`0`** parity diff px |
| Windowed `8×8` Wang-Bovik SSIM Visual Golden QA | `SSIM >= 0.992` | **`v142 = 0.9937`** · **`v143 = 1.0000`** |
| Frozen Core Contracts (`vsvox.py`, `voxel_path_b/*`, `rts_template/*`, `requirements.txt`) | `0 B` diff vs `v1.5.9` · `LLM_CONTRACT <= 145` L | **`0 B` diff** · **`143` lines** · **`6` Python deps** |

Run the full cross-language verification matrix from the repository root:

```bash
# 1. Full Python test, Anti-Drift & AI Singularity suite (381 tests, 0 ResourceWarning)
python3 -W error::ResourceWarning -m unittest discover -s tests -p "test_*.py"

# 2. Node.js WebGL2, Water, Foliage, Motion, VFX, UI, Skills & MCP CLI tests (82 tests) + JS syntax (22 scripts) + npm pack
node --test tests/*.mjs
for f in runtime/*.js frontend/*.js frontend/modules/*.js bin/*.mjs; do node --check "$f" || exit 1; done
npm pack --dry-run --json

# 3. Godot 4.4.1 Headless & Live Vulkan Gates (G1–G36, or fast targeted --gate=G36)
godot --headless --quit --path adapters/godot --script res://vertical_slice/tests/verify_vertical_slice.gd -- --gate=G36
xvfb-run -a -s "-screen 0 1280x720x24" env GODOT_SILENCE_ROOT_WARNING=1 \
  godot --rendering-driver vulkan --audio-driver Dummy --path adapters/godot --script res://vertical_slice/tests/verify_vertical_slice.gd

# 4. Visual Golden SSIM QA & Deterministic 3-Faction Lockstep Probe
python3 scripts/verify_visual_golden.py --check
python3 cli.py sim-probe --factions vanguard,synapse,nomad --ticks 120 --json
```

---

## Project Layout

```text
sprite_stack_studio/
├── VERSION, LICENSE, package.json      # v1.7.1 single source of truth, MIT License, zero-dep npm package
├── .agents/skills.json                 # Antigravity zero-duplication skill discovery -> skills/
├── .claude-plugin/                     # Claude Code plugin & marketplace manifests (voxelstack-skills)
├── bin/voxelstack-skills.mjs           # Zero-dependency npx skills & MCP config CLI (8 agents + safety guards)
├── cli.py                              # Headless CLI (22 subcommands: build, import, export, QA, sim-probe, doc-route)
├── server.py & server_routers/         # FastAPI Web Studio backend & modular /api/v2/* routers (16 MiB caps)
├── engine/                             # Pure-Python compilers (capabilities, doc_router, .vsvox, vscsg/2, rig/IK, spec_kits, motion_qa, vsply/1, .aseprite, vsmap/1, vsroster/1, ST-AN, Track A/B, HTML)
├── frontend/ & runtime/                # Zero-framework WebGL2 Studio (sw.js v287), Track B editor & standalone runtimes
├── skills/                             # 7 progressive-disclosure AI Agent Skills (<= 140 lines each) + 18 references/*.md
├── adapters/blender/                   # Blender .vsvox / Path A export bridge (mesh_voxelizer + smallest-island coloring)
├── adapters/godot/                     # Godot 4.3+/4.4+ runtimes & projects:
│   ├── SpriteStack*.gd & VoxelTerrainCanvas2D.gd   # Unified 2D Engine (Path A+ / Track B)
│   ├── template_2d/                                # Playable Unified 2D starter scene
│   ├── voxel_path_b/                               # Drop-In Path B 3D SDK (10 RD GLSL 450 shaders, LLM_CONTRACT.md)
│   ├── rts_template/                               # Shippable 3-faction pure-int64 Lockstep RTS starter
│   └── vertical_slice/                             # Reference physical showcase, 38 .vsvox assets & Gates G1–G36
├── scripts/                            # Asset builders, SSIM golden runner, Vulkan profiler, headless_scene_critic.py, lockstep_forensics.py, mutation_gate_audit.py & voxelstack_mcp.py (Studio Repo Only)
├── docs/                               # Deep engine reference, AI builder contract, dev plan & showcase media
└── tests/                              # 381 Python tests, 82 Node.js tests & SSIM golden baselines
```

---

## Documentation Map

| Document | Purpose |
| :--- | :--- |
| [docs/ENGINE_REFERENCE.md](docs/ENGINE_REFERENCE.md) | Complete feature encyclopedia (`#1–#20`), per-model Godot 4 / WebGL2 cookbook, release milestones (`v1.0 → v1.6.1`), and full Vulkan visual archive |
| [adapters/godot/README_GODOT4.md](adapters/godot/README_GODOT4.md) | Bilingual (`EN` / `AR`) Godot 4 Path A & Path B runtime integration guide |
| [adapters/godot/voxel_path_b/LLM_CONTRACT.md](adapters/godot/voxel_path_b/LLM_CONTRACT.md) | Frozen `143`-line Path B SDK contract & invariants (verified by Gate `G18-LLM`) |
| [docs/AI_MODEL_BUILDER_CONTRACT.md](docs/AI_MODEL_BUILDER_CONTRACT.md) | `vscsg/1–2` authoring rules, `16/16` `MaterialLUT`, `kitbash_*` macros, `validate-asset` & VFX recipes |
| [docs/VOXEL_ENGINE_DEVELOPMENT_PLAN.md](docs/VOXEL_ENGINE_DEVELOPMENT_PLAN.md) | Mathematical & hardware architecture specification |
| [LICENSE](LICENSE) | MIT License |

<details>
<summary><strong>Machine-Routed CLI Reference Anchors (<code>python3 cli.py doc-route aseprite | map | roster</code>)</strong></summary>

### 15. Bidirectional `.aseprite` Path A Closure & `ST-AN` Normals

- **Lossless Bidirectional Native `.aseprite` Bridge (`engine/aseprite_importer.py`):** Pure-Python (`struct + zlib + numpy`) native `.aseprite` reader & writer (`cli.py export-aseprite` ↔ `cli.py import-slices --watch`) preserving `32-bit RGBA` & `8-bit Indexed`, `Linked Cels`, hierarchical `Group Layer` visibility, `@material`, Frame-`0` `0x2018 Tags`, solid `interior_rgb`, and reorder-proof hidden `@meta` (`origin_canvas_i`, fractional `pivot_xyz`/`attach_xyz`, `motion`, `sockets`, `recoil`).
- **`ST-AN` Anisotropic Normals (`engine/maps.py`):** Structure-tensor guided normals achieve `0.0000°` error on all `6` faces of metallic cubes, `0` zebra striping on `2:1` slopes, and `< 2.5°` mean error on spheres/`smooth_blend`.

```bash
# Lossless round-trip: export any .vsvox -> native .aseprite (with @meta + tags), edit in Aseprite, live hot-compile back
python3 cli.py export-aseprite adapters/godot/vertical_slice/assets/mech_walker.vsvox -o mech_walker.aseprite
python3 cli.py import-slices mech_walker.aseprite --out ./rebuilt_assets --watch
```

### 16. Production RTS Maps (`vsmap/1`), Pure-`int64` Lockstep Spatial Core & Batch Faction Roster Pipeline

- **Deterministic Multi-Biome & Multi-Layer `Q22.10` Maps (`engine/map_builder.py`, `cli.py generate-map` / `validate-map`, `HeightMapTerrain.gd`):** `vsmap/1` stores authoritative Little-Endian `<i4` `heights_q10_i32_zlib_b64`, `splat_rgba8_zlib_b64`, `5` biomes (`temperate`, `desert`, `arctic`, `archipelago`, `urban_ruins`), `2–8` player crystallographic symmetry, `5`-key `nav_spec`, and pier-abutted twin `bridge_arch` spans with RFC-1950 `decompress_dynamic(expected + 1)`.
- **Pure-`int64` `128×128` Lockstep Spatial Core (`RtsFlowField.gd` + `RtsUnitSim.gd`):** `SP-RFF + Q10-FIM` acute-triangle Eikonal flow fields (`0.83%` anisotropy, `D4 = 0`), `Q10-VFC` TTC avoidance + `32`-vox Zipper-Merge bridges, `Q10-ACL` counter-flow lanes, 3D Shadowcasting FOW, `Q10-CBO` confined blast waveguides, and `Q10-VSC` volumetric shadow concealment.
- **Batch Faction Roster Pipeline (`vsroster/1`, `engine/roster_builder.py`, `cli.py build-roster`):**
  Incremental `SHA-256` (`.vsroster_cache.json`) compiler across `.vsvox`, `vscsg/1`, `vscsg/2`, `.aseprite`, `slices`, `4view`, and `.vox` sources, enforcing shared `validate_vsvox_file()`, rival Oklab separation (`ΔE >= 0.18`), team-mask ratio (`>= 1%`), match-partitioned manifests, and exact 1:1 Dual-Atlas LRU budgets (`<= 64 SB` impostor, `<= 16 SB` shadow `max_pages = 1`, `<= 13/16 SB` match target, `<= 254 px` clipping guard).

```bash
# Generate & validate a 4-player arctic vsmap/1 map
python3 cli.py generate-map --biome arctic --players 4 --seed 108 --out ./maps/arctic_4p.vsmap.json
python3 cli.py validate-map ./maps/arctic_4p.vsmap.json --json

# Build & dual-atlas LRU audit a multi-faction roster
python3 cli.py build-roster faction_roster.json --out ./exports/roster_v1 --json
```

### Reference Index

For the full feature-by-feature archive (`#1–#20`), per-model Godot 4 / WebGL2 cookbook, and `v1.0 → v1.6.1` release milestones, see [docs/ENGINE_REFERENCE.md](docs/ENGINE_REFERENCE.md).

</details>
