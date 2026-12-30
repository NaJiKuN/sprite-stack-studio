# VoxelStack Studio v1.6.1

A portable, zero-framework **Dual-Mode 2.5D Sprite-Stacking & True-Voxel RTS Engine Studio** (`Path A` Articulated PNG/Aseprite Sprite-Stacking + **`Path A+ / Turbo`** `sprite_stack_fast.gdshader` Dual-Material `SingleQuadFast`, `1-DC MultiMesh Swarm`, `pusher_cutout`, `ghost_opacity`, `emissive_blink`, `palette_row` swap, `apply_velocity_tilt()`, `trigger_slice_build()`, `Billboard-at-Socket` decals, `_fx_rid` `z_index = 1` dust/muzzle FX, `terrain_occlude_z_vox` cliff occlusion, & lazy `SpriteStackAngleCache2D` + **Unified 2D Voxel-Like Engine & Tileset Pipeline (`v1.6.0`)** (`Track A` `export-tileset` / `export-map-2d` `Wang 16`/`Blob 47` Godot 4.4 `TileSet` + `TileMapLayer`, `Track B` `VoxelTerrainCanvas2D` `1 DC` heightfield raymarch w/ 2-level conservative height pyramid `249,418 B <= 256 KB`, unified `u_point_lights[16]`, per-pixel cliff occlusion + `X-Ray` `tag_byte=4`, terrain-conforming shadows + `360°` MultiMesh swarms via `sync_batch_2d`, hybrid `fow_tex` + 2-bit `256²` `tread_tex` + `u_tactical_rings[16]`, playable `template_2d/` via `--with-2d-template`, `vst2d/1` save/load, `export-terrain-2d`, & live WebGL2 Track B scene editor `track_b_editor_gl.js`) + `Path B` `.vsvox` Hybrid GPU Impostor / 6-DOF 3D SDF Ray-Marching) with a **Drop-In, AI-Native Godot 4.3+ RD Compute SDK** (`10` GLSL 450 RD shaders, `143`-line `LLM_CONTRACT.md`, **5-Skill Progressive-Disclosure AI Agent Skills Suite (`skills/`, `11` `references/*.md`) + zero-dependency `npx` installer (`voxelstack-skills`)** + `.agents/skills.json` + `cli.py doc-route --schema-json` + `author-check`, verified by modularized **`Gates G1–G29`** & isolated **`Gate G18-LLM`** with `0` SDK edits), a **Shippable Multi-Faction Pure-`int64` Lockstep RTS Stack (`vsfactions/1` 3-Faction Asymmetric Tech/Power Grid with `30` Unique Roster Assets + `RtsAtmosphereDirector` 5-Biome Grass/Wind/`#4B Valley Mist`/Pixel Weather + `RtsHeroLightPool` Priority `8/32` `2D-DDA` Hero PointLights + Pure-`int64` Artillery/AA-Homing Ballistics, Turrets & Abilities + `RtsMatchLobby` / `RtsMatchLobbyScene.tscn` Replay Browser + `RtsMatchAssetLoader` + `5` Symmetric `vsmap/1` Biome Maps + `VSRJ`/`VSRS v1–v2` Bit-Exact Replay/Snapshots + `RtsSkirmishAI` Multi-Faction Autopilot + `cli.py sim-probe` + In-Memory Procedural FM/Noise `RtsAudioBus` + `RtsDebugOverlay` `F1–F6` + Live Minimap + `SP-RFF/Q10-FIM/Q10-VFC/Q10-ACL` + 3D Shadowcasting FOW + `Q10-CBO` + `Q10-VSC` + `vsroster/1` Batch Faction Roster Pipeline)**, a **Cloneable RTS Starter Template (`install-sdk --with-template`)**, a **WebGL2 Reference Runtime & Standalone `file://` Single-File HTML Viewers (`export-single-html --mode webgl2|canvas2d` w/ Span-RLE `createTurntableCache`, Unified 5-Mood FX Lab & `window.VoxelViewer`)**, **Modular FastAPI `/api/v2/*` Routers (`ply/build`, `llm/author-check`, `sim/probe`, `export/tileset`, `maps/export-2d`, `maps/export-canvas2d`, `maps/load`, `maps/props`, `doc-route`) & Studio UI**, **Universal Spritesheet & Articulated Path A Exporters (`4`-map composite `dedup_slices` + `z_remap_lut`, pure-NumPy `Scale2x`/EPX `--scale2x-sizes`, `--maps normal,emissive,depth` + `CanvasTexture` `.tres` + `audit_clip_loop_seam`)**, **Z-Stacked Volumetric Character/Mech Animations (`VSVX v1 + TLV ANIM`)**, **Lossless Bidirectional Native `.aseprite` Import/Export (`import-slices --watch` ↔ `export-aseprite`)**, and a **pure NumPy+Pillow Closed-Loop 360° Inverse Reconstruction, Declarative `vsply/1` Slice Compiler, Structural Rig Audit (`FLOATING_PIVOT`, `GROUND_Z_DETACHED`, `SIBLING_REST_OVERLAP`), `BODY_PLANS` + Oklab Surface Patterning, `Look-Round 6-Pass` + `audit_stack_angles`, & `vscsg/2` Kitbash Pipeline**.

Convert **4-view orthographic sprite sheets** (`TOP | SIDE | FRONT | BACK`), **native `.aseprite` files / 2D Sprite-Stacking slice strips** (`import-slices` ↔ `export-aseprite`), **MagicaVoxel `.vox` files**, **Sculta 3D `.glb` bundles**, or a **single reference image** (`build-csg` / `refine-ref`) into classic sprite-stack atlases (`Path A`, with linear `Oklab ΔL=0` `SpriteStack2D` parity) or compact binary **`.vsvox` (`VSVX v1 + TLV`)** voxel volumes (`Path B`) — and assemble complete multi-faction armies (`cli.py build-roster`) and deterministic multi-biome, multi-layer `Q22.10` RTS maps (`cli.py generate-map` / `validate-map`) powered by **`ST-AN` structure-tensor anisotropic voxel normals**, exact Chebyshev $L_\infty$ distance fields, **`MDF-HCR` 4-step Chebyshev chromatic radiosity**, `2×RGBA8` Bucketed LRU Impostors (`32–256 px` with **`CNS-384`** sub-facing relighting, **`OPRT-8` `±8°` rigid-tilt impostors in `1 DC`**, **`16`-facing `IHES` elastic bending**, and unified convex **`GW-MBG`** bevel catchlights), `6-DOF` articulated ray-marching, **`4:1` stitched 2-Tier Concentric Clipmap terrain (`4096²` maps)**, **`1024×2 RGBA8` Gameplay FX LUT**, **`POST_OPAQUE` `112 B` PC single-radius `OS-HAO` + `OSCS` + `OPED` + `#4B Valley Mist` + `13-bit` Depth-Guarded `10-bit` Outlines**, **odd-exact `textureGather` Bilateral Bloom (`32 B` PC)**, **maphack-proof `128×128 RG8` 3D Shadowcasting Fog of War**, **`O(1)` 128-bit `BUILD_GRID` + `<= 32` tactical decals**, **Copy-on-First-Carve separable `RGBA8` voxel destruction + `Brick-Graph BFS` collapse**, **pier-abutted twin overpass bridges**, **L2-hot `256² R16F` 2D-DDA Hero PointLights**, **signed-`R8` `SHAC` (`s_quads[1024]`) + integer-step `CH-BPP` penumbra + `STAM` foliage translucency**, **`8/9` water reflections + `#3` `6-FPS` Shallow Caustics**, **sleep-safe & FOW-clipped `VoxelVfxDirector` (`<= 2` DCs)**, **split-center lockstep-isolated `add_camera_trauma()`**, **`9/9` Strategic Zoom Icon Melt (`<= 4` DCs)**, **64-bit Lockstep Desync Hashing (`20/60/144 Hz` exact)**, **windowed `8×8` SSIM Visual Golden QA**, **`2×2` AI Diagnostic Sheet + `capture_filmstrip_png()`**, and **5-pass Vulkan GPU timestamps**.

---

## Table of Contents

- [Dual-Mode Architecture Overview](#dual-mode-architecture-overview)
- [What's New in v1.6.1](#whats-new-in-v161)
- [What's New in v1.6.0](#whats-new-in-v160)
- [What's New in v1.5.9](#whats-new-in-v159)
- [What's New in v1.5.8](#whats-new-in-v158)
- [What's New in v1.5.7](#whats-new-in-v157)
- [Release Milestones (`v1.0` → `v1.6.1`)](#release-milestones-v10--v161)
- [Quick Start](#quick-start)
- [AI Agent Skills Suite (`5` Skills + Zero-Dep `npx` Installer)](#ai-agent-skills-suite-5-skills--zero-dep-npx-installer)
- [Complete Feature Catalog & Examples](#complete-feature-catalog--examples)
  - [1. Classic 4-View Orthographic Baking (`Path A` + `Path B` Dual Export)](#1-classic-4-view-orthographic-baking-path-a--path-b-dual-export)
  - [2. MagicaVoxel `.vox` & Sculta 3D `.glb` Pipelines + `.vsvox.json` Manifest](#2-magicavoxel-vox--sculta-3d-glb-pipelines--vsvoxjson-manifest)
  - [3. Single-Image 360° Inverse Reconstruction (`vscsg/1`–`vscsg/2`, `build-csg`, `refine-ref`)](#3-single-image-360-inverse-reconstruction-vscsg1vscsg2-build-csg-refine-ref)
  - [4. Binary `.vsvox` v1 Codec, Exact Chebyshev $L_\infty$ DF, 16-Entry `MaterialLUT` & Z-Cutaway](#4-binary-vsvox-v1-codec-exact-chebyshev-l_infty-df-16-entry-materiallut--z-cutaway)
  - [5. Godot 4.3+ Drop-In AI-Native SDK (`install-sdk`, `VoxelViewportRig`, RD Compute)](#5-godot-43-drop-in-ai-native-sdk-install-sdk-voxelviewportrig-rd-compute)
  - [6. 6-DOF Articulated Physics, Closed-Form `ChassisSpringODE`, Recoil & 3D Sockets](#6-6-dof-articulated-physics-closed-form-chassisspringode-recoil--3d-sockets)
  - [7. HeightMap Terrain, Unified Shadows, Depth-Directed Outlines, Camera & RTS Picking](#7-heightmap-terrain-unified-shadows-depth-directed-outlines-camera--rts-picking)
  - [8. Strategic Zoom Icon Melt (`9/9` — Godot 4 & WebGL2)](#8-strategic-zoom-icon-melt-99--godot-4--webgl2)
  - [9. WebGL2 Path B Reference Runtime & FastAPI REST API](#9-webgl2-path-b-reference-runtime--fastapi-rest-api)
  - [10. Living Battlefield (`VoxelEnvironmentModule`, `8/9` Water Reflections, Waves, Grass, Particles & `6-DOF` Debris)](#10-living-battlefield-voxelenvironmentmodule-89-water-reflections-waves-grass-particles--6-dof-debris)
  - [11. Pixel-Art Craft (`Oklab ΔL=0` Lighting, `32` PointLights, Volumetric Damage & 5-Pass Vulkan GPU Profiling)](#11-pixel-art-craft-oklab-δl0-lighting-32-pointlights-volumetric-damage--5-pass-vulkan-gpu-profiling)
  - [12. Volumetric Animations, 2D Slice / Aseprite Bridge & `462`-Unit Swarm Scaling (`v1.4.0`)](#12-volumetric-animations-2d-slice--aseprite-bridge--462-unit-swarm-scaling-v140)
  - [13. Production RTS Gameplay Layer (`v1.4.1–v1.4.2`: 4:1 Clipmap, FX LUT, Zero-Leak `RG8` FOW, Decals, Biomes & RTS Template)](#13-production-rts-gameplay-layer-v141v142-41-clipmap-fx-lut-zero-leak-rg8-fow-decals-biomes--rts-template)
  - [14. Real-Time Voxel Destruction, Layered Bridges, 2D-DDA Hero PointLights & Kitbash/QA (`v1.4.3`)](#14-real-time-voxel-destruction-layered-bridges-2d-dda-hero-pointlights--kitbashqa-v143)
  - [15. Bidirectional `.aseprite` Path A Closure, `vscsg/2` & Zero-DC Innovation Suite (`v1.5.0`)](#15-bidirectional-aseprite-path-a-closure-vscsg2--zero-dc-innovation-suite-v150)
  - [16. Production RTS Maps (`vsmap/1`), Pure-`int64` Lockstep Spatial Core & Batch Faction Roster Pipeline (`v1.5.2`)](#16-production-rts-maps-vsmap1-pure-int64-lockstep-spatial-core--batch-faction-roster-pipeline-v152)
  - [17. Shippable RTS Core, Articulated Path A Batching, Studio `v2` & Visual/Angle QA (`v1.5.3`)](#17-shippable-rts-core-articulated-path-a-batching-studio-v2--visualangle-qa-v153)
  - [18. Multi-Faction RTS Gameplay, `130+` Roster Streaming, `vsply/1` & `Path A Turbo` (`v1.5.4`)](#18-multi-faction-rts-gameplay-130-roster-streaming-vsply1--path-a-turbo-v154)
  - [19. Path A+ Kinetics, Lazy Angle Cache, Zero-WebGL Canvas2D Viewer, `Scale2x` & Rig Audit (`v1.5.5`)](#19-path-a-kinetics-lazy-angle-cache-zero-webgl-canvas2d-viewer-scale2x--rig-audit-v155)
  - [20. Practical Per-Model Cookbook (`8` Shipped `.vsvox` Assets & WebGL2)](#20-practical-per-model-cookbook-8-shipped-vsvox-assets--webgl2)
- [Live Studio & Vulkan `v1.6.0` Visual Showcase](#live-studio--vulkan-v160-visual-showcase)
- [Verification & Automated Test Matrix](#verification--automated-test-matrix)
- [Directory Structure](#directory-structure)
- [Versioning Policy](#versioning-policy)

---

## Dual-Mode Architecture Overview

| Feature | **Path A — Sprite-Stacking** (`SpriteStack2D` / Canvas2D / Native `.aseprite`) | **Path B — `.vsvox` Hybrid Voxel Engine** (`Godot 4.3+ RD Compute` & `WebGL2`) |
| :--- | :--- | :--- |
| **Asset Format** | `metadata.json` v3.0 + `C·N·E·T` PNG slice atlases + **`v1.5.0` lossless bidirectional native `.aseprite`** (`import-slices --watch` ↔ `export-aseprite`, `32-bit RGBA` & `8-bit Indexed`, `@meta`, `@material`, Frame-`0` `0x2018 Tags`, `Linked Cels`) | Binary `.vsvox` **`VSVX v1 + TLV`** (`RG8/RGBA8` `Grid3D` + `SkinTable` + optional Z-stacked `"ANIM"` TLV chunk with `CHUNK_CRITICAL / ADVISORY`, **`0 B` core change across `v1.0–v1.5.0`**) + `<asset>.vsvox.json` manifest |
| **Primary Runtime** | `runtime/sprite_stack_runtime.js` (`z_remap_lut` parity), `adapters/godot/SpriteStack2D.gd` + **`sprite_stack_fast.gdshader`** (`SingleQuadFast` Dual-Material `blend_disabled`, `12-bit RGBA32F slice_lut_tex`, `Z-Run Skip`, `pusher_cutout`, `ghost_opacity`, `emissive_blink`, `palette_row` swap, `apply_velocity_tilt()`, `trigger_slice_build()`, `Billboard-at-Socket` decals, Dirty-Pose CPU Sleep), **`SpriteStackAngleCache2D.gd`** (lazy quantized-yaw 1-Quad LRU cache), & `SpriteStackBatch2D.gd` (`200+` units in `1` `SubViewport` + **`1-DC MultiMesh Swarm`**) | `adapters/godot/voxel_path_b/` (Drop-In SDK, `10` RD GLSL 450 shaders) + `adapters/godot/rts_template/` (Shippable 3-Faction Pure-`int64` RTS Starter + `RtsMatchAssetLoader`), `runtime/voxel_gl_runtime.js` (WebGL2 + standalone `export-single-html --mode webgl2\|canvas2d`) |
| **Rendering Architecture** | Stacked 2D slice layers + lazy angle cache + `ST-AN` normals on compilation | **Bucketed `2048²` LRU Impostor Atlas** (`32–256 px` tiers with Atomic Super-Block Recycling, **`CNS-384`** sub-facing normal re-lighting, **`OPRT-8` `±8°` rigid-tilt impostors in `1 DC`**, **`16`-facing `IHES` elastic bending**, unified convex **`GW-MBG`** bevel catchlights) + **Strict Single-Axis 3D DDA + Exact $L_\infty$ Jump** (`1` instanced OBB draw/part type) + **`4:1` 2-Tier Concentric Clipmap (`4096²` terrain)** |
| **Articulation, Animation & Physics** | Z-yaw + pre-baked X/Y frames + Frame-`0` `.aseprite` tags | Full **6-DOF Quaternion Hierarchy** (`hull -> turret -> gun`) + **Z-Stacked Volumetric `ANIM` Clips** (`<= 64` frames, `Hip Bobbing`, `prewarm_clip`, live `--watch` + `reload_vsvox_asset()`), **`OPRT-8` (`±8°` hills in `1 DC`)**, **Layered Bridges (`add_platform`)**, Gate 4.1 recoil, **Closed-Form `ChassisSpringODE`**, closed-loop treads (`mat_id=5`), & `540°/s` rotor blur (`100% IMPOSTOR`) |
| **RTS Gameplay, VFX & Destruction (`v1.4.2–v1.5.0`)** | — | **`1024×2 RGBA8` FX LUT** (`hit_flash`, `stealth_dither`, `status_tint`, `blueprint_mode`, **`Wet Lower-Z`**, **`IHES` `flex_q`/`H_q`**), **maphack-proof `128×128 RG8` Fog of War**, **`O(1)` 128-bit `BUILD_GRID` + `<= 32` decals**, **Multi-Biome Splatmap/Minimap**, **Copy-on-First-Carve `RGBA8` destruction + `Brick-Graph BFS` collapse**, **LUT-free `VoxelVfxDirector` (`<= 2` DCs)**, & **split-center lockstep-isolated `add_camera_trauma()`** |
| **Living Battlefield (`v1.3.0–v1.5.0`)** | — | **`8/9` upside-down animated water reflections** + **`#3` world-locked `6-FPS` Shallow Caustics**, `1024² @ 1:1 RGBA8` toroidal treads/craters/grass-bend (also driving **`16`-facing `IHES`** bending trees!), `512² @ 2vox RG16F` Velocity-Verlet waves, `O(1)` `8×8` clustered grass (`1 DC`), `2,048` GPU particles + **HDR sparks (`> 1.02`)**, `0.2 ms` GPU craters + flood passability, & `1/60 s` Lockstep `6-DOF` detached turrets (`VoxelDebrisRig`) |
| **Lighting, Shadows & Post-FX (`v1.5.0`)** | Directional projected shadow + opt-in linear `Oklab ΔL=0` bands | **`ST-AN` anisotropic normals** (`0.0000°` flat cube faces), **`MDF-HCR` 4-step Chebyshev radiosity** (team-stripped bounce + emissive bleed + `5`-ray interior), **Linear `Oklab ΔL=0`**, **`#1` Metallic/Fresnel** (Godot + WebGL2), **`STAM`** foliage translucency, **`32` PointLights (`<= 8` 2D-DDA Hero)**, **signed-`R8` `SHAC` (`s_quads[1024]`) + integer-step `CH-BPP` penumbra**, **`POST_OPAQUE` `112 B` PC single-radius `OS-HAO` + `OSCS` + `OPED` + `#4B Valley Mist` + `13-bit` Depth-Guarded `10-bit` Outlines**, & **odd-exact `textureGather` Bilateral Bloom (`32 B` PC)** |
| **RTS Maps, Lockstep Sim & Faction Pipeline (`v1.5.2–v1.5.4`)** | — | **`vsmap/1` `Q22.10` multi-biome maps** (`generate-map`/`validate-map`, pier-abutted twin bridges, RFC-1950 `decompress_dynamic(N+1)`), **`vsfactions/1` 3-faction tech/power grid** (`vanguard`, `synapse`, `nomad`, `2–3` players, pure-`int64` artillery/AA-homing ballistics, rotating turrets, `CMD_USE_ABILITY=14`, `cli.py sim-probe`), **pure-`int64` `128×128` Lockstep Core** (`SP-RFF + Q10-FIM` `0.83%`/`0.54%`/`D4=0`, `Q10-VFC` TTC + Zipper-Merge, `Q10-ACL` counter-flow lanes, **3D Shadowcasting FOW** up to `26` cells w/ zero building self-blindness, `K<=12` dual-slab `DDA`, `Q10-CBO` confined blast waveguide, fused `Q10-VSC` shadow concealment), & **`vsroster/1` `130+`-Asset Match-Partitioned Roster Pipeline (`build-roster` + `RtsMatchAssetLoader`)** (`64 SB` imp / `16 SB` shd, `0 B` non-participating factions) |
| **Strategic Zoom (`9/9`)** | — | Smooth `0.32 s` dissolve (`0.42/0.48` hysteresis) → **`0` voxel parts drawn, `150–462+` units in `1` Instanced Icon Draw Call (`<= 4` total DCs, `0` new LRU bakes, `0` env/VFX DCs)** |
| **AI-Native SDK, Lockstep & QA** | Instant PNG / `.aseprite` decode | `128×128×96` RG8 building loads in **`< 6 ms`**, `143`-line **`LLM_CONTRACT.md`** + `193`-line **`AI_MODEL_BUILDER_CONTRACT.md`** (`16/16` synced `material_id` table), `vscsg/2 smooth_blend` + `6` `kitbash_*` macros, objective `cli.py validate-asset`, `build-roster`, `generate-map`/`validate-map`, `compute_lockstep_hash()`, `verify_visual_golden.py` (`SSIM >= 0.992`), **`capture_ai_diagnostic_sheet()` + `capture_filmstrip_png()`** (`100%` opaque PNGs), `get_gpu_frame_timings()`, & `rig.run_scene_audit()` |

---

## What's New in v1.6.1

**AI Agent Skills Suite (`5` Self-Contained Progressive-Disclosure Skills + `11` `references/*.md`), Zero-Dependency `npm`/`npx` Installer & Automated Anti-Drift Verification** — delivered across `4` gate-locked batches (`K1 -> K2 -> K3 -> K4`) with **`0 B` changes** to `engine/vsvox.py`, `requirements.txt`, `adapters/godot/voxel_path_b/*`, `adapters/godot/rts_template/*`, and `cli.py` (`22` subcommands):

- **`K1` (`v1.6.1-s1`) — 5-Skill Suite, `.agents/skills.json` & `doc-route skills`:**
  - Shipped `5` specialized Agent Skills (`voxelstack-studio`, `voxelstack-sprite-stacking`, `voxelstack-2d-engine`, `voxelstack-godot-path-b`, `voxelstack-maps-rosters-web`), each `<= 140` lines (`73–101` lines) with Agent Skills Open Standard YAML frontmatter, negative-activation guards, self-contained intra-skill links, and `11` detailed `references/*.md` files.
  - Added `.agents/skills.json` (`{"entries": [{"path": "skills"}]}`) for zero-duplication Antigravity auto-discovery and registered the 13th `doc-route` topic **`skills`** (`python3 cli.py doc-route skills --schema-json` and `GET /api/v2/doc-route/skills`).
- **`K2` (`v1.6.1-s2`) — `MIT` `LICENSE`, Zero-Dep `package.json` & Hardened `bin/voxelstack-skills.mjs`:**
  - Added standard `MIT` `LICENSE`, `"type": "module"` `package.json` (`0` dependencies, Node `>= 18`), and non-interactive `bin/voxelstack-skills.mjs` (`list`, `install`, `uninstall`, `doctor`, `8` agents + `all`, `--scope project|global`, `--mode copy|symlink`) with `5` safety guards (`_npx` symlink refusal, `lstatSync` broken-symlink safety, deterministic cumulative `.voxelstack-skills-manifest.json`, `.agents/skills.json` self-collision refusal, and multiline YAML frontmatter + macOS `realpathSync`/Windows `EPERM` handling).
- **`K3` (`v1.6.1-s3`) — Anti-Drift & Clean-Room Suites:**
  - Added `tests/test_voxelstack_skills_cli.mjs` (`node --test`, covering all commands, agents, guards, and `npm pack --dry-run --json`) and `tests/test_v161_skills_and_npm.py` (verifying `cli.py` flags, `/api/v2/*` endpoints incl. `GET /api/v2/doc-route/skills`, GDScript symbols, Agent Skills frontmatter rules, and intra-skill link containment).
- **`K4` (`v1.6.1`) — Atomic Version Bump & Docs:**
  - Atomically bumped `VERSION` and `package.json` to **`1.6.1`** and documented immediate pre-publish `npx` commands alongside post-publish `npm` commands below.

---

## What's New in v1.6.0

**Unified `2D Voxel-Like` Engine, Playable `template_2d/`, 2-Level Conservative Height Pyramid & Live WebGL2 Track B Scene Editor** — delivered across `3` milestones (`U1→U4`, `P1`, `W1→W2`) while keeping `engine/vsvox.py`, `requirements.txt`, `adapters/godot/voxel_path_b/*`, and `adapters/godot/rts_template/*` **`0 B` frozen** (`LLM_CONTRACT.md = 143` lines, `v1.5.9 Lockstep Hash = 3592460399058673855`):

- **Unified 2D Lighting, Per-Pixel Cliff Occlusion, Shadows & `360°` MultiMesh Swarms (`U1–U2`, `+0 DC`):**
  - Shared `u_point_lights[16]` (`u_point_light_pos_rad` / `u_point_light_col_int`) across `voxel_terrain_canvas2d.gdshader` and `sprite_stack_fast.gdshader` with `+part_world_yaw` normal rotation and accumulation after `Oklab ΔL=0` & Palette Lock (`set_point_lights()`, `sync_point_lights_to_batch()`).
  - Zero-extra-VRAM per-pixel cliff occlusion sharing `heights_wet_tex` + `terrain_cam_yaw_rad`, with `X-Ray` **`tag_byte = 4`** (`encode_xray_alpha_tag` / `decode_xray_alpha_tag`) so `Bayer4x4` X-Ray never turns into a black outline blob.
  - Top-down relative-Z terrain-conforming shadow marching (6-FLOP strip reject, bisection, river refraction, adaptive `5..48` sun-occlusion taps, analytical `shadow_rect` padding), plus **`sync_batch_2d()`** and `update_swarm_camera_and_sun()` reusing `free_pool` and `INSTANCE_CUSTOM` for `360°` `MultiMesh` swarms.
- **Hybrid Tactical Layer & Playable `2D-Native` Template (`U3`, `VRAM <= 256 KB`):**
  - `fow_tex` (`129×129 FORMAT_R8`, pre-split `explored/visible` 4-tap filter preventing false `EXPLORED` halos), 2-bit packed **`256²` `tread_tex`** (`64×256 FORMAT_R8`, monotonic `maxi`, `stamp_tread_segment()`, cleared under craters), and terrain-wrapping vector rings **`u_tactical_rings[16]`** (`set_tactical_rings()`).
  - New **`adapters/godot/template_2d/`** (`Game2DStarterScene.tscn`, `Game2DController.gd`, `Game2DCameraRig.gd`, `Game2DHud.gd`) bundled with 3 pre-baked `Path A` assets (`grizzly_v2`, `trooper`, `pine_tree`, ~`64.8 KB`) and installable via **`python3 cli.py install-sdk --out <dir>/addons/voxel_path_b --with-2d-template [--clean]`**.
- **2-Level Conservative Height Pyramid (`P1`):**
  - `pyr_l1_tex` (`8×8` blocks) + `pyr_l2_tex` (`32×32` blocks, `FORMAT_RF`, `+1,088 B` -> **`249,418 B <= 262,144 B`** on `129×129`) with `FixAABB + Analytical 2D Grid DDA` (`MAX_MARCH_STEPS = 512`), negative-dir/signed-zero guards, partial BFS rebuilds on `carve_crater()`, and dynamic `canvas_to_world_pos()`.
- **Live WebGL2 Track B Scene Editor & Hardened APIs (`W1`, `sw.js voxelstack-shell-v279`):**
  - New **`frontend/modules/track_b_editor_gl.js`** (7-texture GLSL ES 3.00 mirror of `U3+P1`, sculpt brushes `Raise/Lower/Smooth/Flatten/Road/Crater + BFS`, `20`-step `Undo/Redo`, RFC-1950 concurrent-drain zlib, chunked Base64, `0/49,152` diff pixels pyramid ON vs OFF in live WebGL2).
  - Unified `vst2d/1` optional `point_lights[]` and `tactical` validation across GDScript, Python, and `tab_map_roster.js` (omitted when empty), dual-branch `.tscn` export (`sync_batch_2d` / `sync_sprite_stack_units`), `16 MiB` streaming body caps in `server_routers/security.py`, and new **`GET /api/v2/maps/load`** & **`GET /api/v2/maps/props`** (`38` unique props, exact `Path A` heights).
- **Gate `G29-v160` & Final Verification (`U4`, `W2`):**
  - Added `verify_g29_v160.gd` (`G1–G29`) and showcase **`docs/media/v160_unified_2d_showcase.png`**; verified **`196/196` Python tests**, **`13/13` Node.js math tests**, **`22/22` `node --check`**, and **`32/32` `SHELL_URLS` HTTP `200`**.

---

## What's New in v1.5.9

**Core Simulation & `Path B` Precision Hardening (`10` Deferred Fixes) + `Track B` `VoxelTerrainCanvas2D` Scene Bridge (`vst2d/1`)** — built as `4` isolated gate-locked batches (`H1 -> H2 -> H3 -> H4`) keeping `engine/vsvox.py`, `requirements.txt`, `LLM_CONTRACT.md` (`143 <= 145` lines), `VoxelDebrisRig.gd`, and all `10` `rd/*.glsl` shaders **`0 B` frozen**:

- **`H1` — RTS Lockstep Simulation Hardening (`M3-01..M3-07`, `RtsFlowField.gd`, `RtsUnitSim.gd`, `RtsGameRoot.gd:1306`):**
  - `M3-01`: `decay_cbo_hazards_tick()` now decays Layer `L1` bridge hazards alongside `L0` (`hazard_sector_mask_u64` returns cleanly to `0`).
  - `M3-02` & `M3-06`: Circular radial `OPRT-8` clamp using `ceil isqrt` (`p^2 + r^2 <= 7744`, `<= 7.734°`), zero-truncating spring velocity step to eliminate `-1 BAM` flat-ground stickiness, and Pure-Swing `q_tilt` parity in `RtsUnitSim.gd` and `RtsGameRoot.gd:1306` (`0.000000°` yaw drift).
  - `M3-03`: Unshifted `Q10` blend and collinear `180°` anti-parallel orthogonal evasion for `WEAPON_AA_HOMING` across all `blend` values (preventing stall, `1.732×` spike, and vertical flips).
  - `M3-04` & `M3-05`: Upper `32`-bit folding in `fnv1a_step()` and length-prefixed UTF-8 `build_queue` hashing in `compute_sim_lockstep_hash()`.
  - `M3-07`: `Q12` integer rational minimax `atan2_bam()` (`<= 0.647 BAM <= 1.0 BAM` max error, `0 libm`, `INT64_MIN`-safe).
  - **Official `v1.5.9 Lockstep Hash`:** **`3592460399058673855`** (verified bit-identical across `20/60/144 Hz + Repeat + VSRS + Replay`).
- **`H2` — `Path B` Precision Hardening (`PB-MATH-04..06`, `VoxelWorldBatch3D.gd`, `voxel_impostor.gdshader`, `HeightMapTerrain.gd`):**
  - `PB-MATH-04`: Exact algebraic inverse `quat_to_zyx_vs()` (`<= 0.00005°` geodesic error in `float32`, zero-quaternion guard, no `±180°` `wrapf` jump).
  - `PB-MATH-05`: Centered `encode_cns384_k` at **`64`** (`[32..96]`, exact `±11.25°` for `16`-facing assets at `0.0 ULP`, matching `float(cns_k - 64)` in `voxel_impostor.gdshader`).
  - `PB-MATH-06`: Parabolic crater rim `4.0 * rim_u * (1.0 - rim_u)` in `stamp_crater()` matching `stamp_crater_q10()` (`<= 0.010 vox` rim delta).
- **`H3` — `Track B` `VoxelTerrainCanvas2D` Scene Bridge (`vst2d/1`, `export-terrain-2d`, `voxelstack-shell-v278`):**
  - Added deterministic **`vst2d/1`** save/load (`export_scene_state_dict`, `import_scene_state_dict`, `save_state_json`, `load_state_json`) with atomic pre-validation, CPU base snapshot, GPU `_height_wet_buf` rebuild, and deterministic `craters[]` replay (`<= 64` craters, `<= 128` units, `pixel_scale ∈ [1.0..8.0]`).
  - Added `cli.py export-terrain-2d` (`22` CLI subcommands), `POST /api/v2/maps/export-canvas2d`, portable `<map>_canvas2d.tscn` + `<map>.vsmap.json` + `<map>_state.vst2d.json` + preview PNG + manifest bundle (`--bundle-scripts` strips `class_name` in copied scripts), and Web Studio **Track B** export/download/load UI (`sw.js` **`voxelstack-shell-v278`**).
- **`H4` — Verification Gate `G28-v159`:**
  - Added `verify_g28_v159.gd` (`G1–G28` Headless + Live Vulkan) verifying all `10` hardenings, `v1.5.9 Lockstep Hash = 3592460399058673855`, `vst2d/1` round-trip, and exported `<map>_canvas2d.tscn` live rendering (`Golden SSIM v142=0.994749 / v143=0.999959`).

---

## What's New in v1.5.8

**Hybrid 2D Voxel-Like Terrain & Tileset Pipeline (`Track A + Track B`)** — bridging classic Godot 4.4 `TileSet`/`TileMapLayer` authoring with real-time `1 DC` orthographic heightfield raymarching, keeping **`8/8` Frozen Invariants Clean** (`0 B` diff in `engine/vsvox.py`, `adapters/godot/voxel_path_b/*`, `requirements.txt`, `RtsUnitSim.gd`, `RtsFlowField.gd`; `LLM_CONTRACT.md = 143 <= 145` lines):

- **Track A — Voxel-Baked 2D Tileset & `vsmap/1` → `TileMapLayer` Exporter (`engine/tileset_exporter.py`):**
  - Added `cli.py export-tileset` and `cli.py export-map-2d` supporting **`Wang 16`** / **`Blob 47`** autotile sets across **5 biomes**, `42.8°` default (`48.59°` / `90°` optional) camera elevation, and `Diffuse + Normal + Depth + AO` companion maps.
  - Emits standalone `SubResource` `.tres` (or `--godot-res-dir` `ExtResource`) **Godot 4.4 `TileSet`** resources wired with `CanvasTexture`, `PhysicsLayer`, `NavigationLayer`, and `TerrainSet`, plus stacked **`TileMapLayer` `.tscn`** scenes and `cli.py doc-route tileset`.
- **Track B — Real-Time `VoxelTerrainCanvas2D` (`VoxelTerrainCanvas2D.gd` + `voxel_terrain_canvas2d.gdshader`):**
  - Single-quad **`1 DC`**, **`0` children**, **`<= 256 KB` VRAM** 2D heightfield terrain featuring `360°` orthographic raymarching, 1-step cliff bisection, `360°`-rotated `PointLight2D` `NORMAL` output, and `Camera2D` signed `VERTEX` parity.
  - Supports live `carve_crater()` with topological river flooding and `SpriteStack2D.terrain_occlude_z_vox` foreground cliff occlusion (`sync_sprite_stack_units()`), bundled with `adapters/godot/vertical_slice/DemoTerrain2DScene.tscn` and automatically installed into `../sprite_stack_2d/` by `cli.py install-sdk`.
- **Web Studio (`sw.js v276`) & FastAPI v2 Endpoints:**
  - Added the `2D Voxel Tileset` subtab, `Export 2D TileMapLayer` control, `POST /api/v2/export/tileset`, and `POST /api/v2/maps/export-2d`, with **`31/31` `SHELL_URLS` HTTP `200`**.
- **Verification — Gate `G27-v158`:**
  - Added modular `verify_g27_v158.gd` (`G1–G27`, Headless + Live Vulkan) and showcase `docs/media/v158_terrain2d_tileset_showcase.png`.
  - Budgets: **`169` Python unit tests**, **`9/9` JS math tests**, **`21/21` `node --check`**, **`8/8` Frozen Invariants `0 B` diff**, **`Leaked RIDs == 0`**, and **`SSIM >= 0.992`**.

---

## What's New in v1.5.7

**Interactive Dust, Pixel Weather, Secondary Kinematics, Shadowed Combat Lights & Unified Web FX Lab** — across 4 incremental batches (`V1–V4`) with **`8/8` Frozen Invariants Clean** (`0 B` diff in `engine/vsvox.py`, `adapters/godot/voxel_path_b/*`, `requirements.txt`, `RtsUnitSim.gd`, `RtsFlowField.gd`; `LLM_CONTRACT.md = 143 <= 145` lines):

- **Batch `V1` — Latent Emitters, Soil-Coupled Dust, `SkinTable` Debris & `RtsAtmosphereDirector`:**
  - Wired latent `type == 1` amphibious wake emitters (`hover_skiff`, `sy_pulse_skiff`, `nm_dune_skiff`), unclipped `half_track_w` ground/mech tread emitters (`env_emitter_radius_vox >= half_track_w + 3.0`), and `type == 2` air downwash emitters.
  - Added O(1) `splat_rgba8` soil-coupled dust (`splat B > 90` road suppression, wet water spray, dry biome dust) and `asset_id` `SkinTable`-sampled ballistic debris on visible unit kills (strictly FOW-gated).
  - Added `RtsAtmosphereDirector.gd`: 5-biome grass & wind presets, `#4B Valley Mist` (disabled on `legacy_skirmish`), pixel weather (`clear`, `sandstorm`, `snowfall`, `ash_rain` with downward buoyancy cap), and automatic sleep at `9/9` strategic zoom (`icon_melt_u >= 0.5`).
- **Batch `V2` — Priority `8/32` Hero PointLights, Radial `OPRT-8` Kinematics, Tiered Damage VFX & `Path A+` `_fx_rid`:**
  - Added `RtsHeroLightPool.gd`: priority-sorted `8/32` `2D-DDA` Hero PointLights with non-linear quadratic `ADSR` envelopes + sustain flicker, graceful demotion above `8`, 8-ray FOW radius clamping, and `9/9` auto-sleep.
  - Implemented render-only radial circular `OPRT-8` secondary kinematics (`Vector2(base_p + vis_pitch, base_r + vis_roll).limit_length(MAX_OPRT8_RAD)` `<= 7.5°`, keeping **`parts_raymarch == 0`**), FOW-gated tiered damage smoke/sparks (`dmg >= 0.35`), and `SpriteStack2D.gd` `_fx_rid` (`z_index = 1`, strictly parented to `get_canvas_item()` — zero `_BatchOutlineViewport` alpha-ID pollution) for `emit_dust_puff()` and `emit_muzzle_flash()`.
- **Batch `V3` — Unified Web FX Lab, Contract Fixes & Atomic `sw.js` `v275`:**
  - Fixed WebGL2 viewer contract bugs in `engine/html_exporter.py` and `frontend/viewer3d_gl.js`: moved `groundTheme` into `options.groundTheme`, replaced dead `bloom:` with `options.bloomStrength`, and passed `lighting.hueShiftStrength`.
  - Unified 5-mood presets (`studio`, `noon`, `dusk`, `desert-haze`, `cyber-night` + `"night"` alias) across WebGL2, zero-WebGL Canvas2D, and Studio FX Lab, adding interactive `Cursor PointLight` (`viewRelative: true`), `Play/Pause` + frame scrubber, `6-DOF Recoil` + `muzzleFlash`, bounded `Tilt/Dust` preview (`<= 6.5°`), and `window.VoxelViewer` / `postMessage` parity (`sw.js` **`voxelstack-shell-v275`**).
- **Batch `V4` — Gate `G26-v157` & Quantitative Performance/Invariant Budgets:**
  - Added modular `verify_g26_v157.gd` (aliases `G26`, `G26-V157`, `G26-ATMOSPHERE`) and live Vulkan showcase `docs/media/v157_atmosphere_vfx_showcase.png`.
  - Budgets: **`8/8` Frozen Invariants**, **`CombatDC <= 18`**, **`9/9 StratDC <= 4`**, **`Shadow SB <= 13/16`**, **`Leaked RIDs == 0`**, **`SSIM >= 0.992`**, **`157/157` Python tests**, **`9/9` JS math tests**, and **`21/21` `node --check`**.

---

## What's New in v1.5.6

- **30 Unique 3-Faction Roster Assets (`P1`):** `18 vsply/1` + `12 vscsg/2` assets across `vanguard`, `synapse`, and `nomad` (`Tier 1–3`, `10` unique `asset_id`s per faction, `0` shared placeholders, **`30/30 author-check PASS`**), with Tier-3 heavy mechs at `1.60×` voxel height × `1.30` `model_scale` (`2.08×` rendered height inside `T32`, `r_xy <= 11.03 <= 18.0`, `+0 SB`). All `6` legacy `part_rigs` and `2` legacy `clip_tables` remain intact. Verified `3-FFA` late steady budget: **`14 / 64 SB` Impostor** and **`12 / 16 SB` Shadow** (`<= 13/16`).
- **5 Pre-Baked Symmetric Biome Maps, Match Lobby & Balance Probe (`P2`):** Shipped `skirmish_valley`, `desert_canyon`, `arctic_ridge`, `archipelago_straits`, and `urban_ruins` with diagonal `[0, 2]` 1v1 spawns and dry navigable resource nodes. Added `RtsMatchLobby` + `RtsMatchLobbyScene.tscn` (`Lobby (L)` hotkey) with `.vsrs/.vsrj/.meta.json` disk replay/snapshot persistence and browser, plus quantitative 12-match `sim-probe` balance calibration (`balance_report_v156.json`).
- **Web Studio v2 Parity (`P3`):** Added `vsply/1` editor, unified `author-check` cards with `repair_hint` and `strip_png_b64`, `16 SB` `match_partitioned` matchup audit matrix, async `Semaphore(1)` `POST /api/v2/sim/probe` (`shell=False`, timeout/cancel `kill+wait`), Path A `dedup_summary` savings view, and `GET /api/v2/doc-route/{topic}` (`sw.js` `voxelstack-shell-v274`).
- **Gate `G25-v156` Verification & Live Vulkan Showcases (`P4`):** Added `verify_g25_v156.gd` (aliases `G25`, `G25-V156`, `G25-V160`) covering roster decode/rig bounds, lobby/replay exact lockstep hash (`4025291557610109387`, `T=60`), and Live Vulkan 3-FFA showcase: **`CombatDC = 6 <= 18`**, **`9/9 StratDC = 3 <= 4`**, **`Shadow SB = 4 / 16 (<= 13)`**, **`Impostor SB = 4 / 64`**, **`0` leaked RIDs (`orphans_delta = 0`)**, and Golden `SSIM >= 0.992`.

---

## Release Milestones (`v1.0` → `v1.6.1`)

| Release / Commit | Key Capabilities Delivered |
| :--- | :--- |
| **`v1.6.1` (`K1→K4`)** | **AI Agent Skills Suite (`5` Skills + `11` `references/*.md`), Zero-Dependency `npx` Installer (`voxelstack-skills`), `MIT` `LICENSE`, `.agents/skills.json`, `doc-route skills` & Anti-Drift Suites (`engine/vsvox.py`, `requirements.txt`, `voxel_path_b/*`, `rts_template/*`, `cli.py` `0 B` frozen):** `5` self-contained `<= 140`-line skills (`voxelstack-studio`, `voxelstack-sprite-stacking`, `voxelstack-2d-engine`, `voxelstack-godot-path-b`, `voxelstack-maps-rosters-web`) with dual-context (`Studio Repo` vs `Exported Godot Project`) portability; `GET /api/v2/doc-route/skills` & `cli.py doc-route skills --schema-json` (`13` topics); `bin/voxelstack-skills.mjs` (`list`/`install`/`uninstall`/`doctor`, `8` agents + `all`, `5` safety guards, deterministic `.voxelstack-skills-manifest.json`); `tests/test_voxelstack_skills_cli.mjs` & `tests/test_v161_skills_and_npm.py`; atomic `VERSION`/`package.json` bump to **`1.6.1`**. |
| **`v1.6.0` (`U1→W2`)** | **Unified `2D Voxel-Like` Engine, Playable `template_2d/`, 2-Level Height Pyramid, Live WebGL2 Track B Scene Editor & Gate `G29-v160` (`engine/vsvox.py`, `requirements.txt`, `voxel_path_b/*`, `rts_template/*` `0 B` frozen):** unified `u_point_lights[16]` (`+0 DC`), per-pixel cliff occlusion + `X-Ray` `tag_byte=4`, terrain-conforming shadows (`5..48` sun taps, river refraction) + `360°` MultiMesh swarms (`sync_batch_2d`, `free_pool`, `INSTANCE_CUSTOM`); hybrid `fow_tex` (`R8`, pre-split 4-tap) + 2-bit `256²` `tread_tex` (`R8`) + `u_tactical_rings[16]`; playable `adapters/godot/template_2d/` (`--with-2d-template`, `grizzly_v2`/`trooper`/`pine_tree`); 2-level conservative height pyramid (`FixAABB + Analytical 2D Grid DDA`, `249,418 B <= 256 KB`); `frontend/modules/track_b_editor_gl.js` (7-texture GLSL ES 3.00, sculpt/crater/BFS, `20`-step `Undo/Redo`, RFC-1950 zlib), `GET /api/v2/maps/load`, `GET /api/v2/maps/props`, `16 MiB` streaming caps, `sw.js` **`voxelstack-shell-v279`** (`32` URLs, `22` JS files); Gate **`G29-v160`** (`196/196` Python, `13/13` Node.js, `0` leaked RIDs). |
| **`v1.5.9` (`H1→H4`)** | **10 Precision Hardenings (`M3-01..M3-07`, `PB-MATH-04..06`) + `Track B` `VoxelTerrainCanvas2D` Scene Bridge (`vst2d/1`) & Gate `G28-v159` (`engine/vsvox.py`, `requirements.txt`, `LLM_CONTRACT.md=143`, `VoxelDebrisRig.gd`, `rd/*.glsl` `0 B` frozen):** `L1` bridge hazard decay (`M3-01`), circular `ceil isqrt` `OPRT-8` + zero-truncating spring + Pure-Swing parity (`M3-02/06`), unshifted `WEAPON_AA_HOMING` + `180°` evasion (`M3-03`), upper-32-bit `fnv1a_step` + length-prefixed `build_queue` hash (`M3-04/05`), `Q12` rational `atan2_bam <= 0.647 BAM` (`M3-07`), official **`v1.5.9 Lockstep Hash = 3592460399058673855`** (`20/60/144 Hz + Repeat + VSRS + Replay`); exact `quat_to_zyx_vs()` (`PB-MATH-04`), `CNS-384` center `64` (`[32..96]`, `0.0 ULP`, `PB-MATH-05`), parabolic `stamp_crater()` rim (`PB-MATH-06`); `VoxelTerrainCanvas2D` `vst2d/1` save/load, `cli.py export-terrain-2d`, `POST /api/v2/maps/export-canvas2d`, Web Studio Track B UI (`voxelstack-shell-v278`); Gate **`G28-v159`** (`G1–G28` Headless + Live Vulkan, `Golden SSIM v142=0.994749 / v143=0.999959`). |
| **`v1.0` (`c3fd3b1`)** | Dual-mode `.vsvox` v1 codec (`RG8/RGBA8` + `df_zlib` + `MaterialLUT`), exact Chebyshev $L_\infty$ DF, WebGL2 Path B runtime (`runtime/voxel_gl_runtime.js` + `/runtime/path_b_demo.html`), `/api/vsvox/{build_token}`, and base Godot 4 adapter. |
| **`v1.1` (`5393a80`)** | Godot 4.3+ `RenderingDevice` GLSL 450 Compute Baker (`2×RGBA8` Impostors, `R8` Sun-Relative Shadows, unified `RG16F` mask), `CompositorEffect` outline, `20-float` packed `MultiMesh`, `ChassisSpringODE`, and physical RTS Vertical Slice (`G1–G5`). |
| **`v1.2` (`b4812d7`)** | Phase 4A **`9/9` Strategic Zoom Icon Melt** (`0.32 s`, `0.42/0.48` hysteresis, `icon_class` shapes) in both Godot 4 & WebGL2, plus **`Squat & Dive`** longitudinal acceleration/braking pitch coupling (`G6`). |
| **`v1.2.1` (`1481e90`)** | AI-native Drop-In SDK (`cli.py install-sdk`, `LLM_CONTRACT.md`), `VoxelViewportRig` (`0-Frame` linear HDR `EntityID`, ground-plane texel-snapped camera + Sharp-Bilinear AA, `Ray-March + 8-step Bisection` terrain pick, `run_scene_audit()`), lazy `7-bit` Slot + `1-bit` Select depth-directed outlines, closed-form cross-FPS `ChassisSpringODE`, `get_asset_schema()`, `resolve_sockets_world_vs()`, and warn-once diagnostics (`G7–G8` + `G8-VK`). |
| **Post-`v1.2.1` (`c455821`)** | Pure NumPy+Pillow **`vscsg/1` Parametric CSG DSL** & **Closed-Loop 360° Inverse Reconstruction** (`cli.py build-csg`, `cli.py refine-ref`, `docs/AI_MODEL_BUILDER_CONTRACT.md`), solid-hull `direct_contact` roof-inpaint fix in `engine/splitter.py`, and lazy shader initialization fix in `VoxelWorldBatch3D.gd` for assets registered before `_ready()`. |
| **`v1.3.0` (`edeae30`)** | Phase 5 Living Battlefield (`VoxelEnvironmentModule` + `VoxelDebrisRig`): `1024² @ 1:1 RGBA8` toroidal treads/craters/grass-bend, `512² @ 2vox RG16F` Velocity-Verlet water waves (`ALPHA=0.36`, Sponge Border), `8/9` upside-down underside water reflections (`det=+1`, `0-Frame` lag), `80×80` 4-shell grass (`1 DC`), `2,048` GPU ballistic voxel particles (`1 DC`), `0.2 ms` GPU craters + river-breach flood passability, `6-DOF` flying turrets (`only_part_id` / `hidden_parts`), `16` battle PointLights, and `9/9` auto-sleep (`G9–G12`). |
| **`v1.3.1` (`27a27f5`)** | Phase 6 Hardening, Pixel-Art Craft & Telemetry: `18-bit` orthogonal `MODEL_MATRIX[2]` (`9-bit rel_yaw_384` exact `0.0000°` error, rotor camera-lock, `scale`-invariant damage/treads), world/object-locked `bayer4x4` (`0.05%` boiling), cross-FPS `20/30/60/144 Hz` Lockstep determinism for `VoxelEnvironmentModule` & `VoxelDebrisRig`, saturating ref-counted `wreck_mask`, brick-staggered `8×8` clustered grass, Linear-space **Oklab `ΔL=0` Hue-Shifted Lighting** (bit-exact parity across Godot 4, WebGL2 & Python), `4-stage` fragment volumetric damage (`0%` LRU Atlas pollution, reflected in `8/9` water) + `19-bit` buoyant smoke/sparks, micro-greebled `RG8` `power_factory_128` (`45,139 <= 58K`), shadow AABB early-reject, and 5-pass Vulkan GPU timestamps (`get_gpu_frame_timings()`, `G13-CPU` + `G13-VK`). |
| **`v1.4.0` (`01716af`)** | **Unified Engine Core (`Path A → Path B` 2D-Slice Compiler) + Z-Stacked Volumetric Animation (`VSVX v1 + TLV ANIM`) + `462`-Unit Swarm Scaling:** backward-compatible `VSVX v1 + TLV` (`ext_offset/ext_count`, `CHUNK_CRITICAL` reject / `ADVISORY` skip, single Z-stacked `Texture3D(W, D, Z*F)` + `SkinTable`), `cli.py import-slices` (Modes A/B/C + `--watch` live Aseprite hot-reload) & `POST /api/import-slices`, `vscsg/1 + clips` (anti-phase `side-split`, `Hip Bobbing` attach deltas, sparse `socket_deltas`), `trooper.vsvox` (`16` frames / `4` clips, `100%` in `32 px` Slab Tier) & `mech_walker.vsvox` (`3`-part factorized walker), **Atomic Super-Block Recycling**, **Age-Boosted Fanout** + `budget_defer_only` instant snap (`0` chatter), **`16×16` Shared-Memory Tile-Binned Shadows + Night-Safe/Hill-Locked Contact AO** (`~10 ms` for `1,087` quads on llvmpipe!), **`10-bit` fp16-safe EntityID (`1..1,023` units)** + zero ghost OBB outline on prone frame `15`, animated `8/9` water reflections, `reload_vsvox_asset()` + `prewarm_clip()`, `64-bit` `compute_lockstep_hash()`, `capture_ai_diagnostic_sheet()` (`2×2` PNG), full WebGL2 + Studio clip playback parity, and FIFO render-thread RD cleanup (`0` leaked RIDs, `G14-CPU` + `G14-VK`). |
| **`v1.4.1` (`bfca7d1`)** | **Surgical Fixes, `4:1` 2-Tier Concentric Clipmap Terrain (`4096²`) & Pixel-Accurate Picking:** `VsvoxLoader.update_cache()` hot-reload fix, `prewarm_clip(int\|Array)` dual-type signature, per-part `force_raymarch`, frame-aware `get_entity_pick_bounds_vs()`, `CAM_DIST=1024 / CAM_FAR=3072` clipmap camera envelope, `4:1` stitched 2-Tier Concentric Clipmap (`66,912` tris covering `4096²` maps with zero T-junction cracks), click-only `pick_entity_pixel_accurate()` with hover stall guard, and `Gate G15`. |
| **`v1.4.2` (`19d944f`)** | **Production RTS Gameplay Layer & Cloneable RTS Starter Template:** `1024×2 RGBA8` linear Gameplay FX LUT (`hit_flash`, clickable `stealth_dither`, `status_tint`, `blueprint_mode` — `0` extra DCs, reflected in `8/9` water), `POST_OPAQUE` `13-bit` depth-guarded outlines (`0` blueprint/particle outline bleed), texel-snapped `get_entity_hud_rect_px()` (`< 0.5 px` jitter), maphack-proof `128×128 RG8` `VoxelFogOfWar` (zero entity/pick/box/light/debris/particle/smoke leak), `O(1)` 128-bit `BUILD_GRID` + `<= 32` tactical decals, Multi-Biome `RGBA8` `splat_tex` + `generate_minimap_image(128)`, cloneable `adapters/godot/rts_template/` (`cli.py install-sdk --with-template`), and `Gate G16`. |
| **`v1.4.3` (`c55bfbb`)** | **True Voxel Destruction, Layered Bridges, 2D-DDA Hero PointLights, Kitbash/QA & `Gate G18-LLM`:** Copy-on-First-Carve separable $L_\infty$ destruction (`rd/voxel_brick_carve.glsl` on Vulkan-Core `RGBA8`, `r <= 254`, pre-bake GPU sync inside `VoxelRDComputeBaker`, `< 1.1 ms` `Brick-Graph BFS` structural collapse -> `VoxelDebrisRig`, Impostor/OBB interior cavity-AO parity `mean_diff = 0.0039`), layered overpass bridges (`add_platform` / `sample_height_layered` / `bridge_arch.vsvox`), L2-hot `256² R16F` blocker (`768²` window, `3.0` vox/texel, excludes overhang bridges) + 2D Amanatides-Woo DDA Hero PointLights (`<= 8` scene, `<= 4`/px, `0` extra DCs across all 5 surface shaders), `6` `vscsg/1` kitbash macros (`engine/kitbash.py`), `cli.py validate-asset`, windowed `8×8` Wang-Bovik SSIM visual golden runner (`scripts/verify_visual_golden.py`), GPU profiler harness (`scripts/benchmark_gpu_profile.gd`), `Gate G17`, and **isolated `Gate G18-LLM` verification** (`32/32` SDK SHA-256 unchanged, `0` issues, `LLM_CONTRACT.md` tightened to `139` lines). |
| **`v1.5.0` (`6cbff75`, `4A→4D`)** | **Lossless Bidirectional `Path A` (`.aseprite`) Closure, `vscsg/2` & Zero-DC Constrained Innovation Suite (`0 B` `.vsvox` change, `10` RD GLSL 450 shaders, `0` leaked RIDs, `G1–G20`):** **`ST-AN`** anisotropic structure-tensor normals (`0.0000°` flat 6-face cubes, `< 2.5°` spheres), native pure-Python **`.aseprite` reader & writer** (`import-slices --watch` ↔ `export-aseprite`, `32-bit RGBA` & `8-bit Indexed`, `@meta`, `@material`, Frame-`0` `0x2018 Tags`, `Linked Cels`), linear `Oklab ΔL=0` `SpriteStack2D` parity (`G-STAN`, `G20-PathA`); synced `16/16` `material_id` table in `AI_MODEL_BUILDER_CONTRACT.md`, recursive animated **`vscsg/2 smooth_blend`**, objective `validate-asset` lints; uniform `4`-step grid-space **`MDF-HCR`** radiosity, **`CNS-384`** (`88.7%` boundary pop reduction), **`OPRT-8`** (`±8°` rigid-tilt impostors keeping `300/300` tilted tank parts in `1 DC`, `IoU >= 0.97`), unified convex **`GW-MBG`** bevel catchlights (`+0.129` steel edge, `0.0000` flat/concrete/shadow), signed-`R8` **`SHAC`** (`[-16..+111]` vox, `s_quads[1024]`, automatic bridge heights), integer-step **`CH-BPP`** penumbra, **`STAM`** foliage translucency, **`#1` Metallic/Fresnel** (Godot + WebGL2), **`Wet Lower-Z`**; `16`-facing prewarmed **`IHES`** elastic bending trees (`IoU = 1.000`, `0` turn bakes, `root_dx = 0`), single-radius `r=3` **`OS-HAO`** (`0.00000` false-positive max) + **`OSCS`** + **`OPED`** + **`#4B Valley Mist`** (`112 B` PC), odd-exact **`textureGather` Bilateral Bloom** (`32 B` PC, `420×237` `shift = 0.00`), **`#3` `6-FPS` Shallow Caustics**, HDR sparks (`> 1.02`), LUT-free **`VoxelVfxDirector`** (`<= 2` DCs), split-center lockstep-isolated **`add_camera_trauma()`**, and built-in `100%`-opaque **`rig.capture_filmstrip_png()`** (`LLM_CONTRACT.md = 143 <= 150` lines). |
| **`v1.5.2` (`b00f14e→8aeb5d4`, `M1→M4`)** | **Production RTS Maps (`vsmap/1`), Pure-`int64` Lockstep Spatial Core, Batch Faction Roster Pipeline (`vsroster/1`) & `312`-Entity Gate `G21` (`+0` LOC in `VoxelWorldBatch3D.gd` / `VoxelDebrisRig.gd`, `0 B` `.vsvox` change, `10/10` shaders, `0` leaked RIDs):** deterministic multi-biome `Q22.10` maps (`engine/map_builder.py`, `cli.py generate-map / validate-map`, `skirmish_valley.vsmap.json`, pier-abutted cell-aligned twin `bridge_arch` spans + `50`-vox under-arch channel, truncation/oversize-proof `HeightMapTerrain.load_map()` + `_clipmap_mode`-aware `flatten_footprint_q10()` / `stamp_crater_q10()`); unified `128×128` pure-`int64` Lockstep simulation (`RtsFlowField.gd` + `RtsUnitSim.gd`: `SP-RFF + Q10-FIM` acute-triangle Eikonal `open=0.83%, corner=0.54%, D4=0`, `Q10-VFC` intrusive spatial hash + predictive TTC + Zipper-Merge `span_dir` + Layer-1 no-spin reverse, `Q10-ACL` counter-flow lanes, 8-octant **3D Shadowcasting FOW**, `K <= 12` dual-slab `DDA`, `4`-op instant hull-down `-35%`, `6-neighbor BFS` carving, **`Q10-CBO`** confined blast waveguide `arch=2.40x, crater=0.68x, venturi=36,342`, fused **`Q10-VSC`** shadow concealment & `+25%` ambush, and sleep-safe `born` VFX + two-sided `SHAPE_BEAM` / `8`-ray `SHAPE_SHOCKWAVE` FOW clipping + `4`-inner-corner FOW); starter assets `pine_tree.vsvox` & `hover_skiff.vsvox`; batch multi-source **`cli.py build-roster`** (`engine/roster_builder.py`, `SHA-256` cache, Oklab `ΔE >= 0.18`, exact 1:1 Dual-Atlas LRU `64 SB` imp / `16 SB` shd & `<= 254 px` clipping guard); and **`Gate G21-RTS/HBF/CBO/VSC`** (`312` entities: `20/60/144 Hz` Lockstep exact match, `CombatDC = 14 <= 18`, `OPRT8_RM = 0`, `9/9_DC = 3 <= 4` with `vfx=0, env=0`, `SSIM = 1.0000`, `LLM_CONTRACT.md = 143 <= 150`). |
| **`v1.5.3` (`436b037→5145440`, `S1→S4`)** | **Modularized Gate Suite, Shippable Pure-`int64` RTS Replay/AI/Audio Core, Articulated `Path A` Batching, Universal Exporters, Modular Studio `v2`, Standalone HTML Viewer & `Gate G22` (`0 B` `.vsvox` change, `+0` LOC in `VoxelWorldBatch3D.gd` / `VoxelDebrisRig.gd`, `0` edits to `requirements.txt` & `LLM_CONTRACT.md = 143`, `10/10` RD shaders, `0` leaked RIDs):** **`S1`** (`436b037`) deleted `-3,291` duplicate test lines, split `G1–G21` into `4` `RefCounted` gate modules (`verify_vertical_slice.gd` `6,026 -> 140` lines + `Structured Gate Handover Summary`), hardened zero-leak RID disposal & uninitialized reflection VRAM fix in `VoxelEnvironmentModule.gd`, and updated `README_GODOT4.md`; **`S2`** (`5488f9e`) added bit-exact `VSRJ` v1 / `VSRS` v1 (`RtsCommandJournal.gd`, `T=60/61/62/90/120/180` across `20/60/144 Hz` + `F5/F9`), FOW-strict `int64` `RtsSkirmishAI.gd` + `F8` Dual Autopilot (`0-vs-1`), in-memory `16-bit 22050Hz mono` FM+noise procedural `RtsAudioBus.gd` (`0` `.wav` files, `100%` enemy FOW mute), `F1–F6` `RtsDebugOverlay.gd`, live clickable minimap + economy/build queue/tactical orders (`A/P/S/H`), and guarded `clear_runtime_fx()`; **`S3`** (`88f3981`) delivered articulated multi-part `SpriteStack2D.gd` (`clips`, cumulative `dyn_z_delta` `attach_deltas`, `socket_deltas`, `Per-Slice Tight Rect`, idle `_sync_process()`, `z_clip`, `yaw_snap_steps`, `slice_hit_ripple`, `phase_lag_wave`, `squash_stretch`, `load_spritesheet_as_spriteframes()`), `SpriteStackBatch2D.gd` (`100+` units in `1` `SubViewport`, `y_sort_enabled`, `0` leaked RIDs), `engine/spritesheet_exporter.py` (`export-spritesheet` w/ `--maps normal,emissive,depth`, Godot 4.4 `CanvasTexture` `.tres` + `--godot-res-dir`, `audit_clip_loop_seam`, and `export-path-a`), `5` `BODY_PLANS` + deterministic Oklab surface patterning (`|ΔL| <= 0.07`), and clean sibling `sprite_stack_2d/` trio in `cli.py install-sdk`; **`S4`** (`5145440`) added modular `server_routers/` (`/api/v2/*` + `IsolatedAsyncioTestCase` ASGI suite without `httpx`/`pytest`), `snap_reference_grid_mode` + `Look-Round 6-Pass Strip` (`5`-metric audit incl. `flat_cutout_mass_ratio` & `audit_stack_angles` @ `28°/42.8°`), standalone `file://` `export-single-html` (`Cursor PointLight` + WebGL2 Blinn-Phong metallic + `window.VoxelViewer`), `skills/voxelstack-sprite-stacking/SKILL.md` (`67` lines) + `cli.py doc-route`, modular `frontend/modules/` Studio UI (`sw.js` `v268`), and **`Gate G22-v153`** (`61/61` Python tests, `9/9` JS math tests, `G1–G22` Headless + Live Vulkan `0` failures / `0` leaked RIDs, Golden `SSIM = 0.998666 / 0.999961`). |
| **`v1.5.4` (`040fc62→c39d5e8`, `F1→F5`)** | **Multi-Faction Asymmetric RTS Architecture, Pure-`int64` Ballistics & Abilities, `130+`-Asset Partitioned Streaming, Declarative `vsply/1` + Closed LLM Control Loop, `Path A Turbo` (`1-DC MultiMesh Swarm`), & `Gate G23` (`8/8` Frozen Invariants Clean: `0 B` `.vsvox`, `+0` LOC in `voxel_path_b/*`, `10/10` RD shaders, `LLM_CONTRACT.md = 143`, `SKILL.md = 79`, `0` new Python deps, `0` leaked RIDs):** **`F1`** (`040fc62`) introduced data-driven `vsfactions/1` (`factions_v1.json` + `RtsFactionDB.gd`: `vanguard`, `synapse`, `nomad` with Oklab `ΔE ∈ [0.250, 0.336]` + `"legacy_skirmish"` default), `num_factions ∈ {2, 3}`, power grid brownout (`+1` vs `+2` on `req_ticks * 2`) & tech prereqs, and unified `VSRS v2` (`28`-field `projectiles[]` + `VSRS v1` `u_bprog *= 2` decode compat); **`F2`** (`ceff201`) delivered pure-`int64` ballistics (`WEAPON_ARTILLERY` proportional parabolic arc, mid-flight wall impact `hit_layer=0`, bridge no-crater guard, min-range deadzone exclusion; `WEAPON_AA_HOMING` `isqrt_i64` tracking), rotating turrets (`48` facings, power/EMP freeze, separate `static_obs_u8` `0x01`/`0x02` bits), `CMD_USE_ABILITY=14` (`emp_pulse`, `overcharge`, `smoke_screen`, `repair_pulse` + `Q` hotkey), `+3` procedural audio profiles (`artillery`, `missile`, `ability`), zero-self-blindness `self_skip_cells` 26-cell radar vision (`sensor_spire`/`comms_mast`, preserving `18`-cell legacy cap for golden parity), full-footprint `CMD_PLACE_BUILDING` validation before credit deduction, and verified `0.0°`-slope `Slot 2` anchor `(-288,-288)`; **`F3`** (`84a8e13`) added `132`-asset `match_partitioned` Dual-Atlas LRU auditing (`1v1` & `3-FFA` × `3` phases, `match_manifests/*.json`, `diagnostics: list[dict]` in `validate_vsvox_file()`), proactive/lazy `RtsMatchAssetLoader.gd` (`0 B` non-participating factions, `<= 2`/frame staging, `ensure_asset_registered_now()` at all `5` render/carve/wreck/socket/preview sites), `RtsHud.rebind_rig()`, and leak-free `RtsGameRoot.rebuild_match_rig()`; **`F4`** (`b0bea57`) delivered pure-NumPy `vsply/1` slice compiler (`engine/ply_dsl.py`), `4`-map composite `dedup_slices` + `z_remap_lut` parity across `exporter.py`, `slice_importer.py`, `SpriteStack2D.gd`, and `sprite_stack_runtime.js`, `POST /api/v2/ply/build` & `/api/v2/llm/author-check` + `cli.py build-ply / author-check / doc-route --schema-json`, and **`Path A Turbo`** (`sprite_stack_fast.gdshader` `blend_disabled` + `12-bit RGBA32F slice_lut_tex` + safe `Z-Run Skip` + `1/2-Tap Self-Shadow`, dual permanent `fast_material`/`fast_shadow_material`, persistent batch ID encoding across `load_manifest()`, `texelFetch` `1 px` inner outlines, Dirty-Pose CPU sleep, and `1-DC MultiMesh Swarm` w/ expanded `shadow_mesh`); **`F5`** (`c39d5e8`) shipped deterministic `cli.py sim-probe` (`run_sim_probe.gd`), **`Gate G23-Factions`** + **`G23-PATH-A-PERF`** (`verify_g23_factions.gd` + `verify_g23_path_a.gd`), bumped `VERSION` to `1.5.4`, and passed **Live Vulkan `G1–G23` (`0` failures, `CombatDC = 14 <= 18`, `9/9 = 3 <= 4`, `0` leaked RIDs)**, **`79/79` Python tests**, and **Golden `SSIM = 0.998667` (`v142`) / `0.999961` (`v143`)**. |
| **`v1.5.5` (`P1→P2`)** | **Path A+ Kinetics, Lazy Angle Cache, Zero-WebGL Span-RLE `Canvas2D` Viewer, Pure-NumPy `Scale2x` Multi-Size Export, Structural Rig Audit & `Gate G24` (`8/8` Frozen Invariants Clean: `0 B` `.vsvox`, `+0` LOC in `voxel_path_b/*`, `10/10` RD shaders, `LLM_CONTRACT.md = 143`, `SKILL.md = 78`, `0` new Python deps, `0` leaked RIDs):** **`P1`** expanded `sprite_stack_fast.gdshader` and `SpriteStack2D.gd` with dithered oval `pusher_cutout`, front-surface Bayer `ghost_opacity` (`blend_disabled`-safe), `emissive_blink_*` animation without extra frames, `palette_row_*` swaps (`0` atlas duplication), `apply_velocity_tilt()` automatic shear/squash-stretch, `trigger_slice_build()` drop-in construction with auto-sleep, and `attach_socket_decal()` (`Billboard-at-Socket` with Ray-AABB occlusion), plus new **`SpriteStackAngleCache2D.gd`** (lazy quantized-yaw `32/48/72` CPU `ImageTexture` LRU cache with cumulative `parent_id` chains, symmetric `pivot_xy - 0.5` sampling, non-double-darkened shadow, `4n`/`8n` outline, and `apply_to_sprite()`); **`P2`** added `--mode webgl2\|canvas2d --steps 48` to `export-single-html` (compact `< 45 KB` zero-WebGL Span-RLE `createTurntableCache` HTML viewer with full `window.VoxelViewer` + `postMessage` parity), pure-NumPy silhouette-locked `scale2x_slice_rgba()` / `scale2x_guided_volume()` + `--scale2x-sizes` on `export-path-a`, structural rig audit `audit_rig_geometry()` (`FLOATING_PIVOT`, `GROUND_Z_DETACHED`, `SIBLING_REST_OVERLAP`) wired into `build-ply`, `validate-asset`, and `author-check`, `install-sdk` & `include_godot_adapter` wiring for `SpriteStackAngleCache2D.gd`, and **`Gate G24-PATH-A-PLUS`** (`84/84` Python tests, `9/9` JS tests, Live Vulkan `G1–G24` `0` failures, `CombatDC = 14 <= 18`, `9/9 = 3 <= 4`, `0` leaked RIDs, Golden `SSIM = 0.999861 / 0.999959`). |
| **`v1.5.6` (`P1→P4`)** | **30 Unique 3-Faction Roster Assets, 5 Symmetric Biome Maps, Match Lobby & Replay Browser, Web Studio v2 Parity & `Gate G25-v156` (Frozen Invariants Clean: `0 B` `engine/vsvox.py`, `+0` LOC `adapters/godot/voxel_path_b/*`, `LLM_CONTRACT.md = 143`, `0` new Python deps, `0` leaked RIDs):** `30` unique `vanguard`/`synapse`/`nomad` assets (`18 vsply/1` + `12 vscsg/2`, `30/30 author-check PASS`, Tier-3 mechs `1.60×` voxel height × `1.30` `model_scale` (`2.08×` rendered height inside `T32`, `r_xy <= 11.03 <= 18.0`, `+0 SB`), `3-FFA` late steady **`14/64 SB` Impostor** & **`12/16 SB` Shadow**); `5` pre-baked biome maps (`skirmish_valley`, `desert_canyon`, `arctic_ridge`, `archipelago_straits`, `urban_ruins`), diagonal `[0, 2]` 1v1 spawns, `RtsMatchLobby` + `RtsMatchLobbyScene.tscn` + `.vsrs/.vsrj/.meta.json` replay browser, and 12-match `balance_report_v156.json`; Web Studio v2 parity (`vsply/1` editor, `author-check` cards w/ `repair_hint` & `strip_png_b64`, `16 SB` matchup audit matrix, async `Semaphore(1)` `POST /api/v2/sim/probe`, Path A `dedup_summary`, `GET /api/v2/doc-route/{topic}`, `sw.js` `v274`); and **`Gate G25-v156`** (`G25`, `G25-V156`, `G25-V160`: `153/153` Python tests, Live Vulkan `CombatDC = 6 <= 18`, `9/9 StratDC = 3 <= 4`, `ShdSB = 4/16 <= 13`, `ImpSB = 4/64`, `0` leaked RIDs). |
| **`v1.5.7` (`V1→V4`)** | **Interactive Dust, Pixel Weather, Secondary Kinematics, Shadowed Combat Lights, Unified Web FX Lab & `Gate G26-v157` (`8/8` Frozen Invariants Clean: `0 B` `engine/vsvox.py` & `adapters/godot/voxel_path_b/*`, `LLM_CONTRACT.md = 143`, `0` new Python deps, `0` leaked RIDs):** **`V1`** latent `type == 1` wakes, unclipped `half_track_w` treads, O(1) `splat_rgba8` soil-coupled dust (`splat B > 90` road suppression), `asset_id` `SkinTable` debris, and `RtsAtmosphereDirector.gd` (5-biome grass/wind/`#4B Valley Mist`/pixel weather auto-sleeping at `9/9`); **`V2`** `RtsHeroLightPool.gd` (priority `8/32` `2D-DDA` Hero PointLights w/ non-linear `ADSR` & 8-ray FOW clamp), radial circular `OPRT-8 <= 7.5°` secondary kinematics (`parts_raymarch == 0`), FOW-gated tiered damage smoke/sparks, and `SpriteStack2D.gd` `_fx_rid` (`z_index = 1`) Path A+ dust/muzzle FX; **`V3`** WebGL2 contract fixes (`options.groundTheme`, `options.bloomStrength`, `lighting.hueShiftStrength`), unified 5-mood presets across WebGL2/Canvas2D/Studio, interactive `Cursor PointLight`, `Play/Pause` + frame scrubber + `6-DOF Recoil`, `window.VoxelViewer` parity, atomic `sw.js` **`voxelstack-shell-v275`** (`+4` tests in `tests/test_v157_web_fx_contracts.py` -> **`157/157`** Python tests); and **`V4`** `Gate G26-v157` (`G26`, `G26-V157`, `G26-ATMOSPHERE`: `CombatDC <= 18`, `9/9 StratDC <= 4`, `ShdSB <= 13/16`, `0` leaked RIDs, `SSIM >= 0.992`). |
| **`v1.5.8` (`T1→T4`)** | **Hybrid 2D Voxel-Like Terrain & Tileset Pipeline (`Track A + Track B`) & `Gate G27-v158` (`8/8` Frozen Invariants Clean: `0 B` `engine/vsvox.py` & `adapters/godot/voxel_path_b/*`, `LLM_CONTRACT.md = 143`, `0` new Python deps, `0` leaked RIDs):** **Track A** `engine/tileset_exporter.py` (`export-tileset` / `export-map-2d`, `Wang 16`/`Blob 47`, 5 biomes, `42.8°` default / `48.59°` / `90°`, `Diffuse+Normal+Depth+AO`, standalone `SubResource` `.tres` + `--godot-res-dir` `ExtResource`, Godot 4.4 `TileSet` w/ `CanvasTexture`/`PhysicsLayer`/`NavigationLayer`/`TerrainSet`, `TileMapLayer` `.tscn`, `doc-route tileset`); **Track B** `VoxelTerrainCanvas2D.gd` + `voxel_terrain_canvas2d.gdshader` (`1 DC`, `0` children, `<= 256 KB` VRAM, `360°` ortho raymarch + 1-step cliff bisection + `360°` rotated `PointLight2D` `NORMAL`, `Camera2D` signed `VERTEX` parity, live `carve_crater()` w/ topological river flooding, `SpriteStack2D.terrain_occlude_z_vox` cliff occlusion, `DemoTerrain2DScene.tscn`, auto-bundled into `../sprite_stack_2d/`); **Web Studio** (`sw.js v276`, `2D Voxel Tileset` subtab, `Export 2D TileMapLayer`, `POST /api/v2/export/tileset`, `POST /api/v2/maps/export-2d`, `31/31` `SHELL_URLS` HTTP `200`); and **`Gate G27-v158`** (`G1–G27`, `169` Python tests, `9/9` JS + `21/21` `node --check`, `SSIM >= 0.992`). |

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

### 2. Install the Godot 4.3+ Drop-In SDK (+ Path A Trio & Optional Playable RTS Starter)
```bash
# Core Path B SDK + isolated sibling Path A trio (addons/sprite_stack_2d/)
python3 cli.py install-sdk --out ../my_rts_game/addons/voxel_path_b --clean

# SDK + Path A trio + cloneable playable RTS starter scene (rts_template/RtsStarterScene.tscn)
python3 cli.py install-sdk --out ../my_rts_game/addons/voxel_path_b --clean --with-template

# SDK + Path A trio + playable 2D-Native starter scene (template_2d/Game2DStarterScene.tscn)
python3 cli.py install-sdk --out ../my_2d_game/addons/voxel_path_b --clean --with-2d-template
```

### 3. Open or Verify the Included Godot 4.3+ / 4.4+ Vertical Slice (`G1–G29`)
```bash
# Interactive project
godot --path adapters/godot

# Automated modular verification suite G1–G29 (full or targeted --gate=G29 in <1s)
godot --headless --quit --path adapters/godot --script res://vertical_slice/tests/verify_vertical_slice.gd
godot --headless --quit --path adapters/godot --script res://vertical_slice/tests/verify_vertical_slice.gd -- --gate=G29

# Track A: Voxel-baked 2D Tileset & vsmap/1 -> Godot 4.4 TileMapLayer (.tres / .tscn)
python3 cli.py export-tileset --biome desert --mode wang16 --elev-deg 42.8 --out ./out_tileset
python3 cli.py export-map-2d adapters/godot/rts_template/maps/skirmish_valley.vsmap.json --out ./out_map2d
python3 cli.py doc-route tileset

# Deterministic 2P / 3-FFA skirmish balance probe (pure-int64 lockstep JSON telemetry)
python3 cli.py sim-probe --factions vanguard,synapse,nomad --ticks 120 --json

# Declarative vsply/1 authoring, closed-loop LLM author-check & machine-readable schema routing
python3 cli.py build-ply my_unit.vsply.json --out ./out_ply
python3 cli.py author-check my_unit.vsply.json --out ./out_check
python3 cli.py doc-route ply --schema-json

# Universal Path A (4-map dedup + Scale2x multi-size) / Spritesheet / Look-Round / Zero-WebGL Canvas2D HTML
python3 cli.py export-spritesheet adapters/godot/vertical_slice/assets/trooper.vsvox --dirs 16 --shadow projected --outline 1 --maps normal,emissive,depth --out ./out_sheet
python3 cli.py export-path-a adapters/godot/vertical_slice/assets/mech_walker.vsvox --scale2x-sizes 1.5,2 --out ./out_path_a
python3 cli.py export-single-html adapters/godot/vertical_slice/assets/grizzly_v2.vsvox --mode canvas2d --steps 48 --out ./grizzly_2d.html
python3 cli.py look-round adapters/godot/vertical_slice/assets/grizzly_v2.vsvox --out ./out_look_round
python3 cli.py export-single-html adapters/godot/vertical_slice/assets/trooper.vsvox --out ./trooper_viewer.html

# Generate/validate a deterministic Q22.10 RTS map & audit a 130+ multi-faction roster
python3 cli.py generate-map --biome desert --players 4 --seed 42 --out desert_4p.vsmap.json
python3 cli.py validate-map desert_4p.vsmap.json --json
python3 cli.py build-roster faction_roster.json --out ./roster_out --json

# Windowed 8x8 SSIM Visual Golden QA (SSIM >= 0.992)
python3 scripts/verify_visual_golden.py --check
```

---

## AI Agent Skills Suite (`5` Skills + Zero-Dep `npx` Installer)

VoxelStack Studio ships `5` self-contained, progressive-disclosure **Agent Skills** (`SKILL.md` `<= 140` lines each + `11` `references/*.md` files) backed by a zero-dependency Node `>= 18` ESM installer (`bin/voxelstack-skills.mjs`). Each skill separates **Studio Repo** commands/paths (`python3 cli.py ...`, `adapters/godot/...`) from **Exported Godot Project** paths (`addons/...`, `template_2d/`, `rts_template/`), and every skill's frontmatter explicitly excludes generic non-VoxelStack projects to prevent false activation in global scopes.

### Install Commands

**Standard Agent Skills Open Standard (immediate):**
```bash
npx skills add NaJiKuN/sprite-stack-studio
```

**Immediate Pre-Publish GitHub `npx` Installer (works right now without npmjs publish):**
```bash
npx github:NaJiKuN/sprite-stack-studio list
npx github:NaJiKuN/sprite-stack-studio install --agent antigravity --scope project
npx github:NaJiKuN/sprite-stack-studio doctor
npx github:NaJiKuN/sprite-stack-studio uninstall --agent antigravity --scope project
```

**Post-Publish `npm` Registry Commands (once published to npmjs.org):**
```bash
npx voxelstack-skills install --agent claude --scope project
npm install -g voxelstack-skills
```

### Antigravity Zero-Duplication Repo Auto-Discovery

Inside this repository, `.agents/skills.json` points directly to `skills/` (`{"entries": [{"path": "skills"}]}`), so Antigravity discovers all `5` skills automatically with zero duplicated files.

### Supported Agents (`8` + `all`)

Pass `--agent <name|list|all>`, `--scope project|global` (default: `project`), `--skills all|<name,...>`, `--mode copy|symlink` (default: `copy`), `--dry-run`, `--force`, or `--json`:

| `--agent` | Project Path (`--scope project`) | Global Path (`--scope global`) |
| :--- | :--- | :--- |
| `antigravity` *(default)* | `.agents/skills` | `~/.gemini/config/skills` |
| `claude` | `.claude/skills` | `~/.claude/skills` |
| `cursor` | `.cursor/skills` | `~/.cursor/skills` |
| `codex` | `.codex/skills` | `~/.codex/skills` |
| `windsurf` | `.windsurf/skills` | `~/.codeium/windsurf/skills` |
| `copilot` | `.github/skills` | `~/.copilot/skills` |
| `cline` | `.cline/skills` | `~/.cline/skills` |
| `opencode` | `.opencode/skills` | `~/.config/opencode/skills` |

**5 Installer Safety Guards (`bin/voxelstack-skills.mjs`):**
1. Refuses `--mode symlink` when running from an ephemeral `_npx` cache (suggests `--mode copy`, override with `--force`).
2. Uses `lstatSync` (`safeLstat`) across `install`, `uninstall`, and `doctor` so broken symlinks are detected and replaced cleanly without `EEXIST`.
3. Writes a deterministic, cumulatively merged `.voxelstack-skills-manifest.json` in the target root (sorted keys, zero timestamps, zero local absolute paths) to preserve third-party skills and prior selective installs.
4. Refuses `--agent antigravity --scope project` self-collision when `<cwd>/.agents/skills.json` already resolves to the source `skills/` directory (override with `--force`).
5. Uses a multiline YAML frontmatter parser (`>`, `>-`, `|`, `|-`, quoted scalars) with `realpathSync` ancestor traversal-safety (macOS `/var -> /private/var`) and clear Windows `EPERM` symlink guidance.

### The 5 Progressive-Disclosure Skills (`11` `references/*.md`)

| Skill | `SKILL.md` | References (`references/*.md`) | Scope & Dual-Context Portability |
| :--- | :---: | :--- | :--- |
| `voxelstack-studio` | `101` lines | `cli_command_map.md`, `verification_gates.md` | Onboarding, 2D vs 3D track routing, `22` `cli.py` subcommands, `13` `doc-route` topics & gate map (`Studio Repo` + `Exported Godot Project` overview). |
| `voxelstack-sprite-stacking` | `92` lines | `vscsg2_reference.md`, `vsply1_reference.md`, `author_check_gates.md` | `.vsvox`, `vscsg/2`, `vsply/1`, `.aseprite`, `author-check`, `export-path-a`, `import-slices` (`Studio Repo` authoring + exported Path A slice parity). |
| `voxelstack-2d-engine` | `73` lines | `unified_2d_api.md`, `vst2d_and_export.md` | `SpriteStack2D`, `SpriteStackBatch2D`, `SpriteStackAngleCache2D`, `VoxelTerrainCanvas2D`, `vst2d/1`, `export-tileset` / `export-map-2d` / `export-terrain-2d` (`Studio Repo` CLI vs `Exported Godot Project` `addons/sprite_stack_2d/` + `template_2d/`). |
| `voxelstack-godot-path-b` | `75` lines | `path_b_runtime_and_vfx.md`, `rts_lockstep_and_factions.md` | `VoxelViewportRig`, `VoxelWorldBatch3D`, `HeightMapTerrain`, `VoxelVfxDirector`, `RtsUnitSim`, `factions_v1.json`, `.vsrj`, `VSRS v2`, `sim-probe` (`Studio Repo` `adapters/godot/` vs `Exported Godot Project` `addons/voxel_path_b/` + `rts_template/`). |
| `voxelstack-maps-rosters-web` | `78` lines | `rest_api_v2.md`, `maps_rosters_webgl2.md` | `vsmap/1` (`Q22.10`), `vsroster/1`, FastAPI `/api/v2/*` routers & security caps, `track_b_editor_gl.js`, `.aseprite` bridge & `export-single-html` (`window.VoxelViewer`) (`Studio Repo` pipeline & web runtime). |

### CLI & REST Discovery

```bash
python3 cli.py doc-route skills --schema-json
curl -s http://127.0.0.1:8765/api/v2/doc-route/skills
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

### 3. Single-Image 360° Inverse Reconstruction (`vscsg/1`–`vscsg/2`, `build-csg`, `refine-ref`)

Turn a single orthographic pixel-art sprite or perspective concept-art image into a **360°-consistent, 6-DOF articulated `.vsvox`** using pure `Python + NumPy + Pillow` (zero PyTorch/CUDA dependencies). See [docs/AI_MODEL_BUILDER_CONTRACT.md](docs/AI_MODEL_BUILDER_CONTRACT.md) for the full LLM authoring contract (`193` lines, `16/16` synced `material_id` table, compilable `clips[]` & `vscsg/2` examples, and `5`-axis VFX recipe table).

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

Install the self-contained SDK (`0` hardcoded `res://` paths — works on `Forward+ / Mobile` with `10` GLSL 450 `RenderingDevice` Compute shaders, `Compatibility` fallback, and `--headless`) and give AI coding agents the `143`-line [LLM_CONTRACT.md](adapters/godot/voxel_path_b/LLM_CONTRACT.md) (empirically verified by the isolated **`Gate G18-LLM`** subagent benchmark with `32/32` SDK files untouched).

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
- **Unified `RG16F` Shadows & Multi-Select Outlines:** grounded casters write `G = 0` (zero self-shadow acne); elevated aircraft (`caster_layer: 1`) write `G = altitude` to darken roofs underneath. `EntityID` packs a lazy collision-free **`10-bit` fp16-safe slot (`1..1,021`; `1022/1023` = blueprints) + `1-bit` select flag (`bit 10 = 1024`) + `13-bit` depth guard** inside `POST_OPAQUE` `VoxelOutlineCompositor` for crisp depth-directed green borders even inside multi-selected squads (`0` front-unit eating, `0` blueprint/particle outline bleed).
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

### 13. Production RTS Gameplay Layer (`v1.4.1–v1.4.2`: 4:1 Clipmap, FX LUT, Zero-Leak `RG8` FOW, Decals, Biomes & RTS Template)

Built specifically so games and LLMs can ship a complete RTS battlefield out of the box with zero extra render passes or draw-call bloat:

- **`4:1` Stitched 2-Tier Concentric Clipmap Terrain (`HeightMapTerrain.gd`):** terrain grids `> 160²` (e.g. `513×513` covering `4096×4096` world voxels) automatically render in **`66,912` triangles** (`1` seamless stitched mesh, `0` T-junction cracks, `CAM_DIST=1024 / CAM_FAR=3072`).
- **`1024×2 RGBA8` Linear Gameplay FX LUT (`0` Extra DCs, `0%` LRU Pollution, `8/9` Water Parity):** drive per-entity `hit_flash` (`0..1`), clickable outline-safe `stealth_dither` (`0..1`, preserves crisp silhouette while rendering dithered body), `status_tint` (`"cryo" | "shield" | "poison" | "emp" | "overcharge" | Color`), and `blueprint_mode` (`"valid" | "invalid"` using reserved slots `1022/1023` with `13-bit` depth-guarded `POST_OPAQUE` outlines).
- **Maphack-Proof `128×128 RG8` Fog of War (`VoxelFogOfWar.gd`):** single-line `rig.enable_fog_of_war()` masks terrain, water, and grass while strictly filtering enemy entities, hover/pixel picks, box-selects, enemy point lights, emitters, 6-DOF debris, GPU particles, and damaged-unit smoke (`0` information leaks outside visible cells!).
- **`O(1)` 128-Bit `BUILD_GRID`, `<= 32` Tactical Ground Decals & Multi-Biome Splatmap/Minimap:** zero-cost placement grid overlay (`rig.set_build_grid()`), hill-conforming `SELECTION_RING / RANGE_CIRCLE / MOVE_MARKER` decals (`rig.set_ground_decals()`), `5` terrain biome presets (`desert | temperate | arctic | urban | volcanic`) with `paint_road_polyline()`, `generate_minimap_image(128)`, click-only `pick_entity_pixel_accurate()`, and texel-snapped `get_entity_hud_rect_px()` (`< 0.5 px` HUD bar lock).
- **Cloneable RTS Starter Template (`adapters/godot/rts_template/`):** ready-to-run `RtsStarterScene.tscn` + `RtsGameRoot.gd` + `RtsUnitSim.gd` + `RtsHud.gd` installed directly via `cli.py install-sdk --with-template`.

**Example — Gameplay FX, Zero-Leak Fog of War, Tactical Decals, Multi-Biome & Texel-Snapped HUD (GDScript):**
```gdscript
# 1. Biome + road polyline + 128x128 minimap
terrain.set_biome_preset("temperate")
terrain.paint_road_polyline([Vector2(-180, -40), Vector2(0, 0), Vector2(180, 32)], 16.0)
var minimap_img: Image = terrain.generate_minimap_image(128)

# 2. Zero-leak RG8 Fog of War + tactical ground decals
var fow := rig.enable_fog_of_war({"world_size": 1024.0})
fow.begin_vision_update()
fow.reveal_circle_vs(Vector2(-32.0, 20.0), 140.0)
fow.commit_texture(delta)

rig.set_ground_decals([
	{"pos_xy": Vector2(-32.0, 20.0), "radius": 24.0, "type": 0, "color": Color(0.20, 0.94, 0.44)}, # SELECTION_RING
	{"pos_xy": Vector2(-32.0, 20.0), "radius": 88.0, "type": 1, "color": Color(0.28, 0.80, 1.00)}, # RANGE_CIRCLE
])

# 3. Per-entity Gameplay FX + pixel-accurate click picking + texel-snapped health bar
var cloaked_tank := {
	"id": "stealth_01", "asset_id": "grizzly", "pos_vs": Vector3(-32, 20, 0),
	"stealth_dither": 0.65, "status_tint": "shield", "hit_flash": 0.25, "selected": true,
}
var enemy_hidden := {
	"id": "enemy_09", "asset_id": "grizzly", "pos_vs": Vector3(260, 180, 0),
	"fow_team": "enemy", # Auto-hidden from render, shadows, 8/9 water, picks, lights & smoke!
}
var hud_rect: Rect2 = rig.get_entity_hud_rect_px(cloaked_tank, true) # < 0.5 px jitter!
# On MOUSE_BUTTON click ONLY (never hover):
var clicked: Dictionary = rig.pick_entity_pixel_accurate(click_pos, [cloaked_tank, enemy_hidden])
```

---

### 14. Real-Time Voxel Destruction, Layered Bridges, 2D-DDA Hero PointLights & Kitbash/QA (`v1.4.3`)

- **Copy-on-First-Carve Real-Time Voxel Destruction (`VoxelDestructibleVolume.gd` + `rd/voxel_brick_carve.glsl`):**
  - Intact buildings marked `"destructible": true` share their base `asset_id` (**`0` VRAM clones, `0` extra DCs**) until the first `rig.carve_entity_sphere()` hit.
  - Carves directly on Vulkan-Core mandatory `RGBA8` (`grid_mode = 1`) via a 4-pass separable Chebyshev $L_\infty$ distance-field update (`0` shared memory, air sentinel `r <= 254` never `255`), scheduled inside `VoxelRDComputeBaker._execute_batch_rt()` **strictly before** Impostor & Shadow bakes (`0` stale-wall race).
  - Runs 6-neighbor face-connected **`Brick-Graph BFS` (`< 1.1 ms`)** to detach unsupported overhanging islands directly into `VoxelDebrisRig` with identical `4-tap` interior cavity AO & scorch across Impostor and OBB (`mean_diff = 0.0039`).
- **Layered Overpass Bridges (`add_platform` / `sample_height_layered` / `bridge_arch.vsvox`):**
  - Register overpass decks (`{id, min_xy, max_xy, deck_z, ramp_len, ramp_axis, is_overhang}`) so ground units drive smoothly **over** the bridge deck while boats/units pass **underneath**; bridges with `"is_overhang": true` + `"shadow_caster_z_override": 24.0` cast crisp sun shadows onto lower units while staying excluded from the Hero PointLight blocker so under-bridge lights shine cleanly.
- **L2-Hot `256×256 R16F` Blocker & 2D Amanatides-Woo DDA Hero PointLights (`0` Extra DCs):**
  - Sliding `256×256 R16F` (`128 KB`, `768²` world window, `3.0` vox/texel, `24`-vox snap, `0.00 ms` steady state, 5-point conservative `max` catches `4`-vox thin walls at any yaw, excludes `is_overhang` bridges).
  - Up to **`8` `"hero_shadow": true`** lights per scene (`<= 4`/pixel) trace a true 2D Amanatides-Woo DDA (`max_steps = 32`, `3.3`-vox normal bias, `0` `45°` self-shadowing) across **all 5 surface shaders** (`terrain`, `impostor`, `raymarch`, `water`, `grass`).
- **Deterministic Kitbash Macros, Asset Validator & Windowed SSIM Golden QA:**
  - `6` composable `vscsg/1` kitbash macros in `engine/kitbash.py` (`kitbash_treads`, `kitbash_turret_octa`, `kitbash_rotor_blades`, `kitbash_biped_rig`, `kitbash_radar_dish`, `kitbash_factory_bay`).
  - `cli.py validate-asset <file.vsvox> [--role infantry|vehicle|aircraft|building] [--json]` verifies binary headers, skin caps, DF sanity, `32 px` infantry budget, and socket hierarchy.
  - Pure-NumPy windowed `8×8` Wang-Bovik SSIM regression runner (`scripts/verify_visual_golden.py --check`, threshold `>= 0.992`) + live Vulkan GPU profiler (`scripts/benchmark_gpu_profile.gd`).

**Example — Live Voxel Carving, Layered Bridge & 2D-DDA Hero PointLight (GDScript + CLI):**
```gdscript
# 1. Register an overpass bridge deck over a carved river
terrain.carve_river_channel(0.0, 34.0, 9.0, 0.0, 0.0)
terrain.add_platform({
	"id": "river_bridge", "min_xy": Vector2(-16.0, -48.0), "max_xy": Vector2(16.0, 48.0),
	"deck_z": 24.0, "ramp_len": 16.0, "ramp_axis": "y", "is_overhang": true,
})
var bridge_ent := {
	"id": "bridge_01", "asset_id": "bridge_arch", "pos_vs": Vector3(0.0, 0.0, 0.0),
	"quat_vs": Quaternion(Vector3(0, 0, 1), PI * 0.5),
	"is_static_building": true, "is_overhang": true, "shadow_caster_z_override": 24.0,
}

# 2. Sample layered height for units driving over or under the bridge
var deck_z: float = terrain.sample_height_at_layer(0.0, 0.0, 24.0, 14.0)  # -> 24.0 (on bridge)
var under_z: float = terrain.sample_height_at_layer(0.0, 0.0, -4.0, 14.0) # -> -9.0 (riverbed)

# 3. Copy-on-First-Carve building destruction + Brick-Graph BFS island collapse
var bldg_ent := {
	"id": "factory_01", "asset_id": "power_factory", "pos_vs": Vector3(92.0, 24.0, 0.0),
	"is_static_building": true, "destructible": true, # 0 extra DCs until first carve!
}
var carve_res: Dictionary = rig.carve_entity_sphere(bldg_ent, Vector3(62.0, 16.0, 32.0), 18.0)
print("Carved voxels=", carve_res["voxels_carved"], " islands=", carve_res["detached_islands"])

# 4. 2D-DDA Shadowed Hero PointLight glowing cleanly underneath the bridge arch!
lighting["point_lights"] = [
	{"pos_vs": Vector3(0.0, 0.0, 10.0), "radius": 84.0, "color": Color(0.26, 0.90, 1.0), "intensity": 1.6, "hero_shadow": true},
]
```

```bash
# Validate any compiled .vsvox asset against role budgets (infantry / vehicle / aircraft / building)
python3 cli.py validate-asset adapters/godot/vertical_slice/assets/trooper.vsvox --role infantry --json
python3 cli.py validate-asset adapters/godot/vertical_slice/assets/bridge_arch.vsvox --role building --json
```

---

### 15. Bidirectional `.aseprite` Path A Closure, `vscsg/2` & Zero-DC Innovation Suite (`v1.5.0`)

`v1.5.0` delivers **9 zero-DC constrained algorithmic innovations** plus lossless bidirectional 2D↔3D authoring — with **`0` bytes changed** in the `.vsvox` core binary format, **`<= 18` combat DCs (`<= 4` at `9/9`)**, **`10` verified RD GLSL 450 shaders**, and **`0` leaked Vulkan RIDs**:

- **Lossless Bidirectional Native `.aseprite` Bridge (`engine/aseprite_importer.py`) & `ST-AN` Anisotropic Normals (`engine/maps.py`):**
  - Pure-Python (`struct + zlib + numpy`) native `.aseprite` **reader & writer** (`cli.py export-aseprite` ↔ `cli.py import-slices --watch`) preserving `32-bit RGBA` & `8-bit Indexed`, `Linked Cels`, hierarchical `Group Layer` visibility, exact RGB/indexed `@material`, Frame-`0` `0x2018 Tags`, solid `interior_rgb`, and reorder-proof hidden `@meta` (`origin_canvas_i`, fractional `pivot_xyz`/`attach_xyz`, `motion`, `sockets`, `recoil`).
  - **`ST-AN`** structure-tensor guided normals achieve **`0.0000°`** error on all `6` faces of metallic cubes, `0` zebra striping on `2:1` slopes, `< 2.5°` mean error on spheres/`smooth_blend`, and `< 2°` material-boundary isolation (`0.000 ms` GPU cost).
  - **`SpriteStack2D`** (`Path A`) gains opt-in linear `Oklab ΔL=0` hue-shifted `shading_bands` with `0.0000` legacy drift (`palette_lock` bit-exact).
- **Recursive Animated `vscsg/2` `smooth_blend` & Objective `validate-asset`:**
  - `{"type": "smooth_blend", "k": 2.0, "children": [...]}` blends analytical SDF primitives (`box`, `chamfer_box`, `cylinder`, `capsule`, `sphere`, `ellipsoid`) inside `mirror_x` and animated `clips[]` skeletons with `3D Bayer 4×4` transitions (`0` seams, `0` bulge clipping).
- **Unit & Surface Craft (`MDF-HCR` + `CNS-384` + `OPRT-8` + `GW-MBG` + `SHAC` + `CH-BPP` + `STAM` + `#1` + `Wet Lower-Z`):**
  - **`OPRT-8`:** packs `12-bit` pure-swing tilt into `INSTANCE_CUSTOM.y` (`0.0` ULP exact) so **`100+` tanks (`300` parts) on `±8°` hills stay `100% IMPOSTOR` in `1 DC`** (`0` new LRU bakes, `IoU >= 0.97`, seamless `7.9°→8.1°` handback).
  - **`CNS-384` + `GW-MBG`:** continuous sub-facing normal relighting cuts `48`-facing boundary pop by **`88.7%`** (`EID_diff = 0`), while convex-only `GW-MBG` adds `+0.129` crisp `1-px` steel bevel catchlights (`texel_world <= 1.45` on Impostor & OBB, `0.0000` on flat/concrete/shadowed faces).
  - **`MDF-HCR`:** uniform `4`-step grid-space Chebyshev chromatic radiosity adds team-stripped bounce, glowing cyan/plasma bleed (`+0.231`), and symmetric `5`-ray carved-cavity shading (`Imp vs OBB fg_MAE = 0.00227`).
  - **`SHAC` (`s_quads[1024]`) + `CH-BPP` + `STAM` + `#1 Metallic/Fresnel` + `Wet Lower-Z`:** signed `R8` (`[-16..+111]` vox) eliminates negative-Z barrel clipping and automates bridge/elevation shadow heights; integer-step `CH-BPP` casts soft Bayer penumbras from tall towers/aircraft over terrain & water; `STAM` illuminates backlit foliage (`mat_id=8`); wading units darken realistically at the waterline.
- **`16`-Facing `IHES`, Single-Radius `OS-HAO`/`OSCS`/`OPED`/`#4B Mist`, Odd-Exact `textureGather` Bilateral Bloom, `#3 Caustics`, `VoxelVfxDirector` & Split-Center Trauma:**
  - **`IHES`:** single-part ground-rooted props marked `"elastic_flex": 0.0..1.0` bend `360°` under wind, blast shockwaves, and rotor downwash in `16`-facing prewarmed `IMPOSTOR` mode (`+0` DCs, `0` turn bakes, `root_dx = 0`, `EntityID IoU = 1.000`, Rodrigues crown relighting).
  - **`POST_OPAQUE` (`112 B` PC) + `POST_TRANSPARENT` (`32 B` PC):** single-radius `r=3` `OS-HAO` (`0.00000` false-positive drift on ramps/walls/meadows, `-0.168` wall contact creases), `OSCS` + `OPED` internal creases, world-locked `#4B Valley Mist` (active even when `outline_mode == 0`), and odd-viewport-exact (`420×237`, `shift = 0.00`) `textureGather` depth-occluded Bilateral Bloom (zero `2×2` cutouts, restores `cur.a = 1.0`).
  - **`rig.enable_vfx()`, `rig.add_camera_trauma()`, `#3` `6-FPS` Caustics & `rig.capture_filmstrip_png()`:** 1-shader LUT-free `MultiMesh` VFX (`<= 2` DCs, auto-sleeps at `9/9`), integer-art-pixel trauma with explicit `sim_center_vs`/`present_center_vs` split (`0` drift on Grass, Clipmap, `8/9` Reflections, Picking, HUD & Lockstep), and built-in `100%`-opaque N-frame motion strip capture.

**Example — Lossless `.aseprite` Round-Trip, `vscsg/2 smooth_blend`, `IHES` Bending Trees, `VFX`, Trauma & Filmstrip (CLI + JSON + GDScript):**
```bash
# Lossless round-trip: export any .vsvox -> native .aseprite (with @meta + tags), edit in Aseprite, live hot-compile back!
python3 cli.py export-aseprite adapters/godot/vertical_slice/assets/mech_walker.vsvox -o mech_walker.aseprite
python3 cli.py import-slices mech_walker.aseprite --out ./rebuilt_assets --watch
```

```json
{
  "schema": "vscsg/2",
  "asset_id": "organic_turret",
  "parts": [{
    "id": "body", "parent_id": null, "attach_xyz": [0, 0, 0], "mirror_x": true,
    "ops": [{
      "type": "smooth_blend", "k": 2.0,
      "children": [
        {"type": "sphere", "center": [0, 0, 7], "radius": 6.0, "color": "#586878", "material_id": 1},
        {"type": "capsule", "p0": [0, 4, 7], "p1": [0, 14, 9], "radius": 2.0, "color": "#2d3748", "material_id": 12}
      ]
    }]
  }]
}
```

```gdscript
# Opt-in LUT-free VFX (<= 2 DCs), elastic IHES pine tree, split-center trauma & 6-frame opaque filmstrip QA
var vfx := rig.enable_vfx()
vfx.spawn_beam(Vector3(-24, 12, 10), Vector3(36, 12, 10), Color(0.25, 0.90, 1.0), 1.4, 0.35)
vfx.spawn_shockwave(Vector3(12, 8, 2), 26.0, Color(0.35, 0.92, 1.0), 0.45)
rig.add_camera_trauma(0.45) # integer art-px shake; 0 Lockstep/Grass/Reflection/Picking drift!

var pine_ent := {
	"id": "pine_01", "asset_id": "pine_tree",
	"pos_vs": Vector3(24.0, 12.0, terrain.sample_height(24.0, 12.0)),
	"elastic_flex": 0.95, # 16-facing prewarmed IHES bending (+0 DCs, IoU=1.000)
}
# Capture a 100%-opaque 6-frame animated strip PNG for VLM/agent inspection
rig.capture_filmstrip_png("user://v150_filmstrip.png", func(_i, step_dt):
	rig.render_frame([pine_ent], lighting, step_dt)
, 6, 1.0 / 60.0)
```

---

### 16. Production RTS Maps (`vsmap/1`), Pure-`int64` Lockstep Spatial Core & Batch Faction Roster Pipeline (`v1.5.2`)

`v1.5.2` turns the core engine into an end-to-end RTS production and deterministic simulation platform without touching a single byte of `.vsvox`, `VoxelWorldBatch3D.gd`, `VoxelDebrisRig.gd`, or the `10` frozen RD shaders:

- **Deterministic Multi-Biome & Multi-Layer `Q22.10` Maps (`engine/map_builder.py`, `cli.py generate-map / validate-map`, `HeightMapTerrain.gd`):**
  - `vsmap/1` stores authoritative Little-Endian `<i4` `heights_q10_i32_zlib_b64` (exact half-away-from-zero parity with GDScript `round()`), `splat_rgba8_zlib_b64`, `4` core biomes (`desert`, `arctic`, `archipelago`, `urban_ruins`) + `temperate` (`skirmish_valley.vsmap.json`), `2–8` player crystallographic symmetry (`n = 8` octagonal orbit `a/b = 1 + sqrt(2)`), lean `5`-key `nav_spec`, and pier-abutted cell-aligned twin `bridge_arch` spans (`X ∈ [-64..+64], y = ±28.0`, `0.000`-vox abutment step + `50`-vox under-arch channel clearing `20×30×7` `hover_skiff` by `+2.0` vox).
  - `HeightMapTerrain.gd` enforces one-way `heights_q10` authority, truncation/oversize-proof RFC-1950 `decompress_dynamic(expected + 1)` + signed `get_32()`, `_clipmap_mode`-aware `flatten_footprint_q10()` & `stamp_crater_q10()`, and monotonic `get_terrain_version()` across all mutations.
- **Unified `128×128` Pure-`int64` Lockstep Spatial & Crowd Core (`RtsFlowField.gd` + `RtsUnitSim.gd`, `0` `libm`, `0 B VRAM`):**
  - **`SP-RFF + Q10-FIM`:** `8×8` `16×16` sectors solved via clearance-gated upwind acute-triangle Eikonal sweeps (`open_anisotropy = 0.83% < 0.9%`, `90°` corner error `= 0.54% < 1.5%`, exact `D_4 == 0` symmetry).
  - **`Q10-VFC + Q10-ACL`:** `O(U)` ascending-`uid` intrusive spatial hash (`cell_head_i16[16384]` + `unit_next_i16[512]`), predictive integer TTC avoidance, FOW-isolated opposing-army counter-flow lanes (`cell_flow_u8[2]`), and bulletproof `32`-vox Zipper-Merge `span_gate` with live `span_dir ∈ {-1, 0, +1}` reservation and Layer-1 no-spin reverse.
  - **Dual-Slab 3D Shadowcasting FOW + `K <= 12` `DDA` + `Q10-CBO` + Fused `Q10-VSC`:** single atomic mutation hook `_on_bricks_mutated_rect()`, `6-neighbor BFS` carving (`0`-tick breach FOW/LOS while upper lintels block high gunships), `4`-op instant hull-down (`-35%`), confined blast waveguide (`T_vert = 0`, `2.40×` under-arch amplification, `0.68×` crater rim attenuation, `36,342` Venturi breach jet, `0` shroud hazard leak), fused single-march volumetric shadow concealment (`-45%` spotting, `<= 24` vox bridge air canopy cap, carved sunbeam exposure, `+25%` ambush), combined `(slope + spring_tilt) <= ±7.8°` `OPRT-8` clamp (`100% IMPOSTOR`), sleep-safe `born` VFX flashes, two-sided `SHAPE_BEAM` & `8`-ray `SHAPE_SHOCKWAVE` FOW clipping, and rotated `4`-inner-corner FOW.
- **Batch Faction Roster Pipeline & Exact 1:1 Dual-Atlas LRU Calculator (`engine/roster_builder.py`, `cli.py build-roster`):**
  - Incremental `SHA-256` (`.vsroster_cache.json`) compiler across `.vsvox`, `vscsg/1`, `vscsg/2`, `.aseprite`, `slices`, `4view`, and `.vox` sources, enforcing shared `validate_vsvox_file()`, rival Oklab separation (`ΔE >= 0.18`), team-mask ratio (`>= 1%`), footprint tolerance, and exact 1:1 parity with `VoxelWorldBatch3D.gd` / `VoxelAtlasLRU.gd` / `VsvoxLoader.gd` (`<= 64 SB` impostor, `<= 16 SB` shadow `max_pages = 1`, `OPRT-8 = 0 SB`, per-clip `shadow_stride`, `IHES` `16/48`, `destructible_concurrent_clones`, and `<= 254 px` clipping guard reporting exact safe `sun_el_deg`).

**Example — Generating/Validating a `vsmap/1` Map, Auditing a `vsroster/1` Faction Roster & Stepping Pure-`int64` Lockstep Sim:**
```bash
# 1. Generate & validate a 4-player arctic vsmap/1 map (converged 2-layer Q10-FIM symmetry check)
python3 cli.py generate-map --biome arctic --players 4 --seed 108 --out ./maps/arctic_4p.vsmap.json
python3 cli.py validate-map ./maps/arctic_4p.vsmap.json --json

# 2. Build & dual-atlas LRU audit a multi-faction roster (incremental SHA-256 cache -> rebuilt=0 on warm runs)
python3 cli.py build-roster faction_roster.json --out ./exports/roster_v1 --json
```

```gdscript
# Pure-int64 Lockstep map load + fixed LCM=7200 tick + zero-maphack 3D FOW (adapters/godot/rts_template/)
var lr: Dictionary = terrain.load_map("res://rts_template/maps/skirmish_valley.vsmap.json")
var wz: float = float(terrain.water_level_q10) / 1024.0
env = rig.enable_environment({"water_level_z": wz, "water_reflections": true, "grass": true, "particles": true})
rig.attach_terrain(terrain)
fow = rig.enable_fog_of_war({"world_half_w": terrain.world_half_w, "world_half_d": terrain.world_half_d, "grid_size": 128})
rig.enable_vfx()

sim.init_sim(_sdk_dir, terrain, lr.get("map", {}))
sim.step_fixed_units(120) # Exact 1/60s LCM=7200 step (bit-identical across 20 / 60 / 144 Hz!)
fow.set_vision_masks(sim.get_explored_mask(0), sim.get_vis_mask(0))
fow.commit_texture(delta)
var lockstep_hash: int = sim.compute_sim_lockstep_hash()
```

---

### 17. Shippable RTS Core, Articulated Path A Batching, Studio `v2` & Visual/Angle QA (`v1.5.3`)

`v1.5.3` completes both sides of the dual-mode platform — turning `rts_template/` into a replayable, AI-driven, audio-synthesized RTS game foundation and elevating `Path A` 2D Sprite-Stacking to articulated multi-part 100-unit batching, universal multi-map spritesheet export, modular Studio `v2` tooling, standalone `file://` HTML viewing, and agent-first `SKILL.md` QA — while preserving **`0` edits** across all frozen invariants (`engine/vsvox.py`, `VoxelWorldBatch3D.gd`, `VoxelDebrisRig.gd`, `requirements.txt`, `10/10` RD shaders, and `LLM_CONTRACT.md = 143` lines):

- **Bit-Exact Replay (`VSRJ`/`VSRS`), Dual Autopilot AI, Procedural Synth Audio & `F1–F6` Overlay (`adapters/godot/rts_template/`):**
  - `RtsCommandJournal.gd`: pure-`int64` `VSRJ` v1 command journal (`13` `CmdType`s) + `VSRS` v1 compressed snapshots (`decompress_dynamic(expected + 1)` + `FNV-1a`) preserving full time-distributed simulation state (`_vis_buckets`, `_sector_cache` sign-extended to `PackedInt32Array`, `shadow_mask_u8`, `faction_intel_u16`, `touched_blast_nodes`, `carve_history`, `terrain_wet_mask`, economy & `ai_states`), achieving bit-exact `compute_sim_lockstep_hash()` parity across `T = 60, 61, 62, 90, 120, 180` at `20 / 60 / 144 Hz` (`F5` save / `F9` restore with full `__destr_*`, debris, VFX, and instant FOW sync).
  - `RtsSkirmishAI.gd`: FOW-strict pure-`int64` FSM per faction (`0`/`1`), `next_eval_tick = 30`, `replay_mode` guard, and `F8` Dual Autopilot (`0-vs-1`) live skirmishes alongside resource harvesting, `5`-slot factory build queues + rally points, and `A/P/S/H` tactical orders (`Attack-Move`, `Patrol`, `Stop`, `Hold-Fire`).
  - `RtsAudioBus.gd`: zero-`.wav` in-memory `16-bit 22050 Hz mono` procedural `FM + Filtered Noise + Exponential Envelope` synthesizer (`fire`, `laser`, `blast`, `hit`, `build`, `ui`) + `register_stream()` overrides, 16-voice `AudioStreamPlayer2D` pool, strict enemy FOW mute (`100%` silent behind shroud), and unified quadratic attenuation + stereo pan around `_cam_center`.
  - `RtsDebugOverlay.gd` & `RtsHud.gd`: `F1–F6` tactical telemetry layers (`Q10-FIM`, `3D FOW`, `Q10-CBO`, `Q10-VSC`, `Q10-ACL/span_dir`, live stats — hidden by default `+0` DCs) and a clickable live minimap with credits, build-queue bar, and Autopilot status.
- **Articulated `Path A`, `Per-Slice Tight Rect`, `SpriteStackBatch2D`, Universal Exporters & `BODY_PLANS`:**
  - `SpriteStack2D.gd` + `SpriteStackBatch2D.gd`: full multi-part `clips`, cumulative `dyn_z_delta` `attach_deltas` (`mech-legs -> mech-torso -> mech-gun-0`), `socket_deltas`, `Per-Slice Tight Rect` (`-40–70%` transparent overdraw + empty-slice skipping), idle `_sync_process()` (`0%` CPU when static), stack-native kinetics (`z_clip`, `yaw_snap_steps`, `slice_shear_xy`, `squash_stretch` w/ `sub_draws <= 8`, `phase_lag_wave`, `slice_hit_ripple`, `trigger_slice_scatter`), `load_spritesheet_as_spriteframes()`, and **`100+` articulated units rendered in `1` shared `SubViewport`** (`y_sort_enabled`, unified non-double-darkened shadows, `0` leaked RIDs).
  - `engine/spritesheet_exporter.py` (`cli.py export-spritesheet` & `export-path-a`): single-pass `ST-AN`-shaded DDA baking with `--maps normal,emissive,depth` (`+cb["up"]` Godot 4.4 `canvas.glsl` normal space), Godot 4.4 `CanvasTexture` `.tres` (`--godot-res-dir`), automated `audit_clip_loop_seam()` (`com_delta_px`, `boundary_iou`, `seam_ratio`), and unflattened multi-part `Path A` bundles with `z_base_local` & `tight_rects`.
  - `engine/csg_voxel.py`: `5` proportional `BODY_PLANS` (`biped_trooper`, `quadruped_mech`, `tracked_hull`, `vtol_craft`, `turret_bunker`) + deterministic Oklab procedural surface patterning (`panel_seams`, `rivet_trim`, `bayer_weathering`, `|ΔL| <= 0.07`).
- **Modular Studio `v2`, `Look-Round 6-Pass`, Standalone `file://` HTML Viewer & Official Agent `SKILL.md`:**
  - `server_routers/` + `frontend/modules/`: clean `/api/v2/*` FastAPI routers (`csg/build`, `ref/refine`, `ref/look-round`, `validate-asset`, `maps/generate`, `maps/validate`, `roster/build`, `export/*`) with zero-dependency `IsolatedAsyncioTestCase` ASGI tests and a modular Studio `v1.5.3` drawer (`sw.js` `v268`).
  - `engine/inverse_ref.py`: `snap_reference_grid_mode()` (statistical mode RGB + hard binary alpha) and `render_look_round_strip()` (`6` passes `Albedo | Normal | Depth | Emissive | AO-Light | Final` at `1×` + `4× NEAREST`) with `5` automated audits (`baked_shadow_audit`, `orphan_speckle_ratio`, `oklab_l_span`, `flat_cutout_mass_ratio`, and **`audit_stack_angles()`** measuring low-angle `28°` slice gaps & `42.8°` gameplay silhouette fill).
  - `engine/html_exporter.py` (`cli.py export-single-html`): zero-CORS classic-`<script>` IIFE embedding the WebGL2 runtime + Blinn-Phong metallic `Cursor PointLight` (`vrY = (z_light * cosE - syUp) / sinE`) + clip/mood bar + programmatic `window.VoxelViewer = { setClip, seek, setMood, setCursorLight, getMetrics, dispose }`.
  - `skills/voxelstack-sprite-stacking/SKILL.md` (`67` lines) + `cli.py doc-route <topic>` (`csg`, `aseprite`, `map`, `roster`, `vfx`, `spritesheet`, `skill`, `--list`) for minimal-context LLM guidance.

**Example — Exporting Multi-Map Spritesheet, Look-Round Audit, Standalone HTML & 100-Unit Path A Batch:**
```bash
# 1. Universal 16-dir spritesheet + Godot 4.4 CanvasTexture normal/emissive/depth + loop-seam audit
python3 cli.py export-spritesheet adapters/godot/vertical_slice/assets/trooper.vsvox \
  --dirs 16 --shadow projected --outline 1 --maps normal,emissive,depth \
  --godot-res-dir assets/trooper --out ./exports/trooper_sheet

# 2. Articulated multi-part Path A bundle (tight_rects + clips + attach_deltas + socket_deltas)
python3 cli.py export-path-a adapters/godot/vertical_slice/assets/mech_walker.vsvox --out ./exports/mech_path_a

# 3. 6-Pass Look-Round Strip + 5-metric visual & angle gap audit (28° / 42.8°)
python3 cli.py look-round adapters/godot/vertical_slice/assets/grizzly_v2.vsvox --out ./exports/look_round

# 4. Zero-CORS standalone file:// interactive WebGL2 HTML viewer + window.VoxelViewer
python3 cli.py export-single-html adapters/godot/vertical_slice/assets/trooper.vsvox --out ./exports/trooper_viewer.html

# 5. Context-routed LLM documentation & official Sprite-Stacking SKILL.md
python3 cli.py doc-route skill && python3 cli.py doc-route spritesheet
```

```gdscript
# Articulated Path A 100-unit single-SubViewport batch & runtime spritesheet loading (Godot 4)
const _Stack2D := preload("res://addons/sprite_stack_2d/SpriteStack2D.gd")
const _Batch2D := preload("res://addons/sprite_stack_2d/SpriteStackBatch2D.gd")

var batch := _Batch2D.new()
add_child(batch)
for i in range(100):
	var u := _Stack2D.new()
	u.position = Vector2((i % 10) * 64.0, (i / 10) * 56.0)
	batch.add_child(u)
	u.load_manifest("user://mech_path_a/metadata.json")
	u.play_clip("walk", true)
	u.set_part_angle_deg("mech-torso", 35.0) # Independent torso aim + automatic Hip Bobbing!

# Load exported spritesheet + CanvasTexture normal map directly from disk (no .import/.ctex required)
var frames: SpriteFrames = _Stack2D.load_spritesheet_as_spriteframes("user://trooper_sheet/trooper_sheet.json")
```

---

### 18. Multi-Faction RTS Gameplay, `130+` Roster Streaming, `vsply/1` & `Path A Turbo` (`v1.5.4`)

`v1.5.4` upgrades both engine paths from core tooling into a complete multi-faction RTS production and ultra-fast `Path A` runtime ecosystem — maintaining **`8/8` Frozen Invariants** (`0 B` `.vsvox` binary change, `+0` LOC in `adapters/godot/voxel_path_b/*`, `10/10` Path B RD shaders, `LLM_CONTRACT.md = 143` lines, `0` new Python dependencies, and `SSIM >= 0.992`):

- **Data-Driven 3-Faction Asymmetric Tech/Power Grid & Pure-`int64` Ballistics (`adapters/godot/rts_template/`):**
  - `data/factions_v1.json` + `RtsFactionDB.gd` (`vsfactions/1`): three asymmetric factions (`vanguard`, `synapse`, `nomad` with Oklab team separation `ΔE ∈ [0.250, 0.336]`, plus `"legacy_skirmish"` default), supporting `2–3` active players, power brownout (`+1` vs `+2` on `req_ticks * 2`), tech prerequisite tags, and verified `0.0°`-slope `Slot 2` spawn anchor `(-288, -288)` with dry plateau rally points.
  - Pure-`int64` ballistics & tactical combat (`RtsUnitSim.gd`, `RtsFlowField.gd`, `RtsCommandJournal.gd`, `RtsAudioBus.gd`): `28`-field `VSRS v2` `projectiles[]` (`VSRS v1` `u_bprog *= 2` decode compatible), `WEAPON_ARTILLERY` (`176`-vox proportional parabolic arc, min-range deadzone exclusion, mid-flight Layer-0 wall detonation `hit_layer=0`, bridge no-crater guard), `WEAPON_AA_HOMING` (`152`-vox `isqrt_i64` tracking & air-over-bridge strike fix), rotating turrets (`48` facings, power/EMP freeze, separated `static_obs_u8` bits `0x01` wreck vs `0x02` turret), `CMD_USE_ABILITY = 14` (`emp_pulse`, `overcharge`, `smoke_screen`, `repair_pulse` + `Q` hotkey), zero-self-blindness `26`-cell `sensor_spire`/`comms_mast` 3D shadowcasting vision (`self_skip_cells`, preserving `18`-cell legacy golden parity), full-footprint `CMD_PLACE_BUILDING` validation prior to credit deduction, `+3` procedural audio profiles (`artillery`, `missile`, `ability`), and deterministic `cli.py sim-probe` (`run_sim_probe.gd`).
- **`130+`-Asset Match-Partitioned Roster Streaming & Leak-Free Rig Rebuilding (`engine/roster_builder.py`, `RtsMatchAssetLoader.gd`):**
  - `budget_mode: "auto" | "all_facings" | "match_partitioned"` audits all pairwise `1v1` and `3-FFA` matchups across `early / mid / late` phases (`<= 64 SB` Impostor, `<= 16 SB` Shadow, `<= 64 / 96 MB` VRAM, rotating turrets `48` facings) and emits `match_manifests/<faction_id>.json` + `shared.json` with `tech_unlock_buildings`; `validate_vsvox_file()` preserves `errors: list[str]` while emitting structured `diagnostics: list[dict]`.
  - `RtsMatchAssetLoader.gd` registers only `shared + Tier 1` at match start (`0 B` for non-participating factions), proactively stages `Tier K -> K+1` (`<= 2` assets/frame), and guards lazy assets synchronously via `ensure_asset_registered_now()` across all `5` runtime sites (`_last_entities`, `get_socket_world_vs`, `tank_wreck`, `__blueprint_preview`, and `F9` `carve_history`), paired with `RtsHud.rebind_rig()` and leak-free `RtsGameRoot.rebuild_match_rig()`.
- **Declarative `vsply/1` Slice Compiler, Closed LLM Control Loop & `4`-Map Composite Slice Deduplication:**
  - `engine/ply_dsl.py`: pure-NumPy, zero-`eval` declarative `vsply/1` compiler supporting `ascii_grid` (`mirror_x`/`mirror_xy`), `extrude`, `taper`/`chamfer`, `loft`, `cut`/`engrave`, `anchor_pins`, `solid_interior: true`, and `thin_runs >= 2×2` diagnostics (`errors: list[str]` + `diagnostics: list[dict]`), wired into `inverse_ref.py`, `POST /api/v2/ply/build`, `POST /api/v2/llm/author-check`, `cli.py build-ply`, `cli.py author-check` (`<= 40`-line JSON card with live `vsvox_ndotl`), `cli.py doc-route <topic> --schema-json`, and `SKILL.md` (`79 <= 145` lines).
  - `exporter.py`, `spritesheet_exporter.py`, `slice_importer.py`, and `runtime/sprite_stack_runtime.js`: `4`-map composite `dedup_slices` (`C·N·E·T` hashed jointly into `z_remap_lut` + `unique_slice_count` while preserving logical `slice_count`) with lossless `export-path-a <-> slice_importer` round-trip (`export_scale`, `canonical_size`, `attach_deltas`/`socket_deltas`) and full web `zRemapLut` support across all `6` JS draw loops.
- **`Path A Turbo` (`sprite_stack_fast.gdshader`, `SpriteStack2D.gd`, `SpriteStackBatch2D.gd`):**
  - `adapters/godot/sprite_stack_fast.gdshader` (isolated outside `voxel_path_b/`): `render_mode blend_disabled` + `discard`, `12-bit RGBA32F slice_lut_tex`, safe empty/`t_enter` `Z-Run Skip`, top-down early-out, `1-Tap/2-Tap Self-Shadow` prior to `shading_bands` & `Oklab ΔL=0`, dual permanent per-part materials (`p["fast_material"]` vs `p["fast_shadow_material"]`), persistent `_batch_encode_id_alpha`/`_batch_unit_id_5b` surviving `add_child()`-before-`load_manifest()`, `texelFetch` `1 px` inner separation outlines (`outline_mode = 0` safe), `Camera2D` culling, zoom-adaptive `z_stride`, Dirty-Pose CPU sleep (`not is_processing()`), and **`1-DC MultiMeshInstance2D Swarm Mode`** (`y_band_height = 0`, asymmetric `main_mesh` + expanded `shadow_mesh`, synchronous `0`-orphan teardown).

**Example — Deterministic `sim-probe`, `vsply/1` Closed-Loop `author-check`, and `Path A Turbo` `1-DC MultiMesh Swarm`:**
```bash
# 1. Deterministic 3-FFA skirmish telemetry probe (identical lockstep_hash across repeated runs)
python3 cli.py sim-probe --factions vanguard,synapse,nomad --ticks 120 --seed 1337 --json

# 2. Compile vsply/1 -> .vsvox and run closed-loop LLM author-check (<= 40 lines JSON)
python3 cli.py build-ply unit.vsply.json --out ./out_ply
python3 cli.py author-check unit.vsply.json --out ./out_check
python3 cli.py doc-route ply --schema-json
```

```gdscript
# Path A Turbo: SingleQuadFast + 1-DC MultiMesh Swarm with expanded shadow_mesh (Godot 4)
const _Stack2D := preload("res://addons/sprite_stack_2d/SpriteStack2D.gd")
const _Batch2D := preload("res://addons/sprite_stack_2d/SpriteStackBatch2D.gd")

var batch := _Batch2D.new()
batch.inner_outline_enabled = true
batch.outline_mode = 1
add_child(batch)

# Mode 1: Dual-material SingleQuadFast articulated unit (batch.add_child before load_manifest supported!)
var hero := _Stack2D.new()
hero.render_mode = _Stack2D.RenderMode.SINGLE_QUAD_FAST
batch.add_child(hero)
hero.load_manifest("user://mech_path_a/metadata.json")

# Mode 2: 1-DC MultiMesh Swarm (y_band_height = 0 default -> 1 main DC + 1 expanded shadow DC)
batch.register_swarm_asset("trooper_swarm", "user://trooper_path_a/metadata.json", {"pixel_scale": 3.0})
batch.set_swarm_instances("trooper_swarm", swarm_instance_dicts) # [{"pos": Vector2(...), "use_team": true, "team_rgb": Color(...)}]
```

---

### 19. Path A+ Kinetics, Lazy Angle Cache, Zero-WebGL Canvas2D Viewer, `Scale2x` & Rig Audit (`v1.5.5`)

`v1.5.5` extends `Path A` 2D Sprite-Stacking and standalone tooling with high-craft kinetic shaders, weak-GPU angle caching, zero-WebGL Span-RLE web previews, crisp `Scale2x` (EPX) multi-size bundles, and structural rig geometry diagnostics — while keeping **`8/8` Frozen Invariants** untouched (`0 B` in `engine/vsvox.py`, `+0` LOC in `adapters/godot/voxel_path_b/*`, `10/10` RD shaders, `LLM_CONTRACT.md = 143` lines, `SKILL.md = 78` lines, and `0` new Python dependencies):

- **`Path A+` Shader FX & Stack Kinetics (`sprite_stack_fast.gdshader`, `SpriteStack2D.gd`):**
  - **Dithered Oval `pusher_cutout`:** `pusher_cutout_enabled` + `set_pusher_world_pos()` carves a crisp Bayer screen-door peek window when foreground units/trees occlude a target (`pusher_body_half_xy`, `pusher_body_up`).
  - **Front-Surface `ghost_opacity`:** Bayer `4×4` screen-door translucency evaluated on the front-most hit pixel — fully compatible with `render_mode blend_disabled;` without internal slice-bleed artifacts.
  - **Zero-Frame `emissive_blink_*` & `palette_row_*` Swaps:** phase-driven emissive pulsing (`emissive_blink_period`, `emissive_blink_duty`, `emissive_blink_phase`) and `palette_rows_tex` row swapping (`set_palette_rows_texture()`) with `0` atlas duplication.
  - **Velocity Tilt, Slice-Build & `Billboard-at-Socket`:** `apply_velocity_tilt()` maps 2D velocity/acceleration into `slice_shear_xy` + `squash_stretch`; `trigger_slice_build()` animates bottom-to-top twisted drop-in construction and auto-sleeps on completion; `attach_socket_decal()` pins `2D` badges/sprites onto articulated sockets with automatic Ray-AABB occlusion.
- **Lazy Quantized Angle-Ring Cache (`adapters/godot/SpriteStackAngleCache2D.gd`):**
  - Bakes quantized yaw bins (`32 / 48 / 72`) lazily on CPU into crisp `1:1` `ImageTexture` LRU entries with cumulative `parent_id` transforms, symmetric `pivot_xy - 0.5` sampling, non-double-darkened projected shadows, optional `4n`/`8n` outlines, and `apply_to_sprite()` — installed automatically into `addons/sprite_stack_2d/` by `cli.py install-sdk`.
- **Zero-WebGL Span-RLE `Canvas2D` Viewer (`engine/html_exporter.py`):**
  - `cli.py export-single-html <asset.vsvox> --mode canvas2d --steps 48 --out viewer.html` emits a compact (`< 45 KB` for `grizzly_v2`) standalone `file://` HTML viewer with **zero WebGL/GLSL dependencies**, powered by byte Span-RLE slices, `bakeSpanSprite()`, lazy `createTurntableCache`, and exact `window.VoxelViewer = { setClip, seek, setMood, setCursorLight, getMetrics, dispose }` + `postMessage` parity.
- **Pure-NumPy Silhouette-Locked `Scale2x` Multi-Size Export (`engine/exporter.py`, `engine/spritesheet_exporter.py`):**
  - `scale2x_slice_rgba()` & `scale2x_guided_volume()` apply exact Eric's Pixel Expansion (`Scale2x`/EPX) driven by `color` routing masks so `normal`, `emissive`, and `team_mask` remain `100%` silhouette-locked with `0` newly invented colors (`cli.py export-path-a <in.vsvox> --scale2x-sizes 1.5,2 --out <dir>`).
- **Structural Rig Geometry Audit (`engine/ply_dsl.py`, `engine/roster_builder.py`):**
  - `audit_rig_geometry()` checks `FLOATING_PIVOT` (`> 2.5` vox joint detachment), `GROUND_Z_DETACHED` (non-aircraft `min_world_z` outside `[-0.5, +1.5]`), and `SIBLING_REST_OVERLAP` (non-parent overlap), surfacing structured entries in `diagnostics[]` and `warnings[]` across `build-ply`, `validate-asset`, and `author-check` without mutating `errors: list[str]`.

**Example — `Scale2x` Path A Export, Zero-WebGL `Canvas2D` Viewer & `SpriteStackAngleCache2D`:**
```bash
# 1. Export Path A bundle + crisp Scale2x (EPX) 1.5x and 2x size variants
python3 cli.py export-path-a adapters/godot/vertical_slice/assets/grizzly_v2.vsvox --scale2x-sizes 1.5,2 --out ./out_pa

# 2. Export ultra-light zero-WebGL Span-RLE Canvas2D standalone HTML viewer
python3 cli.py export-single-html adapters/godot/vertical_slice/assets/grizzly_v2.vsvox --mode canvas2d --steps 48 --out ./grizzly_2d.html
```

```gdscript
# Path A+ kinetics, socket decal, and 1-Quad lazy angle cache (Godot 4)
const _Stack2D := preload("res://addons/sprite_stack_2d/SpriteStack2D.gd")
const _AngleCache2D := preload("res://addons/sprite_stack_2d/SpriteStackAngleCache2D.gd")

var tank := _Stack2D.new()
tank.render_mode = _Stack2D.RenderMode.SINGLE_QUAD_FAST
add_child(tank)
tank.load_manifest("user://out_pa/metadata.json")
tank.trigger_slice_build(0.65, 36.0, 0.5)
tank.apply_velocity_tilt(vel_xy, accel_xy)
tank.attach_socket_decal("muzzle_0", badge_sprite, Vector2(0, -4), true, true)

# Mobile / weak-GPU 1-Quad quantized yaw cache (zero extra SubViewports, 0 leaked RIDs)
var cache := _AngleCache2D.new()
cache.steps = 48
add_child(cache)
cache.load_manifest("user://out_pa/metadata.json")
cache.apply_to_sprite(my_sprite_2d, 45.0, 2.0)
```

---

### 20. Practical Per-Model Cookbook (`8` Shipped `.vsvox` Assets & WebGL2)

All **eight** reference `.vsvox` models live in `adapters/godot/vertical_slice/assets/` alongside their `.vsvox.json` manifests and can be regenerated deterministically at any time:

```bash
python3 scripts/build_vertical_slice_assets.py
```

| Shipped Model (`.vsvox`) | Size & Format | Exact `part_ids` (`W×D×Z`, Frames) | Exact `socket_ids` / `clips` | Signature Capabilities Demonstrated |
| :--- | :---: | :--- | :--- | :--- |
| **`trooper.vsvox`** (`v1.4.0` Infantry Squad) | `35 KB` · `RG8` · `VSVX v1 + TLV ANIM` | `trooper-body` (`18×20×17`, **`16` frames**, `100%` `32 px` Slab Tier) | `muzzle_0` (sparse deltas) · `idle / walk / fire / die` | `300`-trooper swarm in **`8` total DCs**, `10-bit` EntityID (`1..1,021`), per-clip `shadow_stride` (`8` combat / `12` total), zero ghost OBB outline on prone `die` frame `15`, Night-Safe Contact AO, & `prewarm_clip(int\|Array)` |
| **`mech_walker.vsvox`** (`v1.4.0` Factorized Mech) | `26 KB` · `RG8` · `VSVX v1 + TLV ANIM` | `mech-legs` (`6` anti-phase stride frames), `mech-torso` (`1` frame), `mech-gun-0` (`1` frame) | `muzzle_0` · `walk` (`6` frames) | Factorized animated legs (`16` imp / `32` shd facings) + independent `360°` aiming torso + **`Hip Bobbing`** (`+2.0` vox `attach_deltas`) + animated `8/9` water reflections |
| **`grizzly_v2.vsvox`** (Heavy Battle Tank) | `18 KB` · `RG8` · `has_true_underside: true` | `grizzly-hull` (`28×38×17`), `grizzly-turret` (`18×22×16`), `grizzly-gun-0` (`3×17×4`) | `muzzle_0`, `headlight_l`, `headlight_r` | `OPRT-8` (`100% IMPOSTOR` on `±8°` ramps), `ChassisSpringODE` (`Squat & Dive` + `80%` Gyro), Gate 4.1 recoil, `mat_id=5` animated treads, `4-stage` volumetric damage, `6-DOF` flying turret + ref-counted wreck cover |
| **`hover_skiff.vsvox`** (`v1.5.2` Amphibious Craft) | `5.1 KB` · `RG8` · `has_true_underside: true` | `skiff-hull` (`20×30×7`) | `muzzle_0`, `exhaust_0` | Low-profile (`7` vox < `+9.0` vox outer stone arch trim) river assault hovercraft cruising under twin `bridge_arch` spans with `8/9` underside water reflections & hydraulic `Q10-CBO` physics |
| **`pine_tree.vsvox`** (`v1.5.2` Elastic `IHES` Prop) | `6.1 KB` · `RG8` · ground-rooted | `pine-tree` (`16×16×32`, `mat_id=[6, 8]`) | `[]` | Single-part ground-rooted `IHES` tree (`16` prewarmed imp / `48` shd facings, `+0` DCs, `root_dx = 0`, `EntityID IoU = 1.000`) bending `360°` under wind, blast waves & rotor downwash + `STAM` backlit foliage translucency |
| **`gunship.vsvox`** (Assault Helicopter) | `8.8 KB` · `RG8` · `has_true_underside: true` | `gunship-hull` (`24×36×13`), `gunship-rotor` (`30×30×3`) | `wing_l`, `wing_r` | `caster_layer: 1` elevated roof shadows, `540°/s` camera-locked `rotor_blur` (`100% IMPOSTOR`), `6-DOF` banking, `8/9` underside reflection, & river downwash ripples |
| **`bridge_arch.vsvox`** (`v1.4.3` Layered Overpass) | `32.4 KB` · `RG8` · `has_true_underside: true` | `bridge-span` (`96×32×26`, `10,576` skin) | `[]` | Pier-abutted twin-span crossings (`scale = 1.25`, `deck_z = 24.0`, `50`-vox under-arch channel), `is_overhang: true`, `SLAB_ROOF` air shielding, `2.40×` `Q10-CBO` arch amplification, & `8/9` arch reflection |
| **`power_factory_128.vsvox`** (Micro-Greebled Building) | `220 KB` · `RG8` · Gate V8 `< 6 ms` | `power-factory-main` (`128×128×96`, **`45,139 <= 58K`** skin + 3D AO) | `[]` | `is_static_building: true` (`384` facings + hex icon, `256` imp tier, safe `sun_el >= 54.30°`), **Copy-on-First-Carve voxel destruction + `Brick-Graph BFS` collapse**, live `cutaway_z`, `restack_spacing`, & `damage_level` structural burn |
| **WebGL2 Procedural Trio** (`"tank"`, `"gunship"`, `"powerplant"`) | Runtime JS (`vsvox_loader.js`) | `tank` (3 parts), `gunship` (2 parts), `powerplant` (1 part) | `muzzle_0` / `nav_light` | Zero-asset browser sandbox + full WebGL2 `TLV ANIM` / `32 px` LRU / Clip Playback Studio parity |

#### Practical Example 0 — Volumetric Infantry (`trooper.vsvox`) & Factorized Mech Walker (`mech_walker.vsvox`) (`v1.4.0`)
```gdscript
rig.batch.register_vsvox_asset("trooper", "res://vertical_slice/assets/trooper.vsvox")
rig.batch.register_vsvox_asset("mech_walker", "res://vertical_slice/assets/mech_walker.vsvox")

# Optional: pre-warm trooper walk clip across 16 facings before spawning a 300-unit wave (0 first-frame OBB spike!)
rig.batch.prewarm_clip("trooper", "walk", 42.8, 16)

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

## Live Studio & Vulkan `v1.6.0` Visual Showcase

<table>
  <tr>
    <td align="center" colspan="2">
      <img src="docs/media/v160_unified_2d_showcase.png" alt="v1.6.0 Live Vulkan — Gate G29-v160 Unified 2D Voxel-Like Engine: u_point_lights[16], Per-Pixel Cliff Occlusion + X-Ray (tag_byte=4), Terrain-Conforming Shadows, 360-deg MultiMesh Swarms, R8 FoW + 2-bit 256x256 Treads + Tactical Rings & 2-Level Height Pyramid" width="100%" /><br />
      <sub><strong>Godot 4.4.1 Vulkan <code>v1.6.0</code> Gate <code>G29-v160</code> — Unified <code>2D Voxel-Like</code> Engine (<code>VoxelTerrainCanvas2D</code> + <code>SpriteStackBatch2D</code>)</strong> — <code>u_point_lights[16]</code> (<code>+0 DC</code>), per-pixel cliff occlusion &amp; <code>X-Ray</code> (<code>tag_byte=4</code>), terrain-conforming shadows + <code>360°</code> MultiMesh swarms (<code>sync_batch_2d</code>), <code>fow_tex</code> + 2-bit <code>256²</code> <code>tread_tex</code> + <code>u_tactical_rings[16]</code>, &amp; 2-level height pyramid (<code>249,418 B &lt;= 256 KB</code>, <code>0</code> Leaked RIDs)</sub>
    </td>
  </tr>
  <tr>
    <td align="center" colspan="2">
      <img src="docs/media/v158_terrain2d_tileset_showcase.png" alt="v1.5.8 Live Vulkan — Gate G27-v158 Hybrid 2D Voxel Terrain (VoxelTerrainCanvas2D, 1 DC, <= 256 KB VRAM), Live Crater & River Flood, SpriteStackBatch2D Cliff Occlusion & 360-deg PointLight2D NORMAL" width="100%" /><br />
      <sub><strong>Godot 4.4.1 Vulkan <code>v1.5.8</code> Gate <code>G27-v158</code> — Hybrid 2D Voxel-Like Terrain (<code>VoxelTerrainCanvas2D</code> + Track A Tileset)</strong> — <code>1 DC</code>, <code>0</code> children, <code>&lt;= 256 KB</code> VRAM, <code>360°</code> ortho heightfield raymarch + 1-step cliff bisection, live <code>carve_crater()</code> river flooding, <code>PointLight2D</code> <code>NORMAL</code> &amp; <code>SpriteStack2D.terrain_occlude_z_vox</code> cliff occlusion (<code>0</code> Leaked RIDs)</sub>
    </td>
  </tr>
  <tr>
    <td align="center" colspan="2">
      <img src="docs/media/v157_atmosphere_vfx_showcase.png" alt="v1.5.7 Live Vulkan — Gate G26-v157 Atmosphere, Soil-Coupled Dust, Amphibious Wakes, Pixel Sandstorm, #4B Valley Mist, SkinTable Debris & Priority 8/32 2D-DDA Hero PointLights on desert_canyon" width="100%" /><br />
      <sub><strong>Godot 4.4.1 Vulkan <code>v1.5.7</code> Gate <code>G26-v157</code> — Interactive Dust, Pixel Weather &amp; Shadowed Combat Lights</strong> — Soil-coupled dust &amp; road suppression (<code>splat B &gt; 90</code>), <code>type == 1</code> wakes, <code>sandstorm</code> + <code>#4B Valley Mist</code>, radial <code>OPRT-8 &lt;= 7.5°</code> kinematics (<code>parts_raymarch = 0</code>), <code>SkinTable</code> debris &amp; priority <code>8/32</code> <code>2D-DDA</code> Hero PointLights on <code>desert_canyon</code> (<code>CombatDC &lt;= 18</code>, <code>9/9 StratDC &lt;= 4</code>, <code>ShdSB &lt;= 13/16</code>, <code>0</code> Leaked RIDs)</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="docs/media/v156_unique_3faction_showcase.png" alt="v1.5.6 Live Vulkan — 30 Unique 3-Faction Roster Assets (Vanguard, Synapse, Nomad Tier 1-3) on desert_canyon with Twin Arch Bridges (CombatDC=6, ShdSB=4/16, ImpSB=4/64)" width="100%" /><br />
      <sub><strong>Godot 4.4.1 Vulkan <code>v1.5.6</code> Gate <code>G25-v156</code> — 30 Unique 3-Faction Assets</strong> — <code>vanguard</code> (Blue), <code>synapse</code> (Crimson) &amp; <code>nomad</code> (Gold) Tier 1–3 on <code>desert_canyon</code> w/ <code>vg_siege_mech</code>, <code>sy_aegis_walker</code> &amp; twin bridges (<code>CombatDC = 6</code>, <code>9/9 = 3</code>, <code>ShdSB = 4/16</code>, <code>ImpSB = 4/64</code>, <code>0</code> Leaked RIDs)</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/media/v156_lobby_replay_showcase.png" alt="v1.5.6 Live Vulkan — RtsMatchLobby Replays & Snapshots Overlay showing saved .vsrs/.vsrj/.meta.json bundle over desert_canyon 3-FFA" width="100%" /><br />
      <sub><strong>Godot 4.4.1 Vulkan <code>v1.5.6</code> <code>RtsMatchLobby</code> Replay Browser</strong> — Saved <code>.vsrs/.vsrj/.meta.json</code> bundle (<code>v156_desert_3ffa_showcase</code>) w/ one-click <code>Load Snapshot</code> &amp; <code>Play Replay</code> over live <code>desert_canyon</code> 3-FFA</sub>
    </td>
  </tr>
  <tr>
    <td align="center" colspan="2">
      <img src="docs/media/v155_path_a_plus_showcase.png" alt="v1.5.5 Live Vulkan — Path A+ Showcase: Velocity Tilt + Billboard-at-Socket Decal, Front-Surface Bayer Ghost + Pusher Cutout, Palette Row Swap (0 Dup), Slice-Build Drop-In, SpriteStackAngleCache2D 6-Angle Turntable & Pure-NumPy Scale2x 2x" width="100%" /><br />
      <sub><strong>Godot 4.4.1 Vulkan <code>v1.5.5</code> <code>Path A+</code> Showcase (<code>Gate G24</code>, <code>0</code> Leaked RIDs)</strong> — Velocity Tilt + Socket Decal · Front-Surface Bayer Ghost &amp; Pusher Cutout · Zero-Dup Palette Row Swap · Twisted Slice-Build Drop-In · <code>SpriteStackAngleCache2D</code> (<code>steps=48</code>, <code>0</code> Extra SubViewports) &amp; Pure-NumPy <code>Scale2x</code> 2×</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="docs/media/v154_3faction_rts_showcase.png" alt="v1.5.4 Live Vulkan — 3-Faction Asymmetric RTS Showcase (Vanguard, Synapse, Nomad), Power/Tech HUD, Ability (Q), Twin Bridges, Shield/Shockwave VFX & Live Minimap" width="100%" /><br />
      <sub><strong>Godot 4.4.1 Vulkan <code>v1.5.4</code> 3-Faction RTS Showcase (<code>vsfactions/1</code>)</strong> — Vanguard (Blue), Synapse (Crimson) &amp; Nomad (Gold) w/ Power/Tech Grid HUD, <code>Ability (Q)</code>, Live VFX, Twin Bridges &amp; <code>3D FOW</code> (<code>CombatDC = 6</code>, <code>SB = 4/64, 4/16</code>)</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/media/v154_path_a_turbo_swarm.png" alt="v1.5.4 Live Vulkan — Path A Turbo: 12 Articulated SingleQuadFast Heroes (Mech Walkers & Grizzly Tanks) + 144-Unit 1-DC MultiMesh Swarm with 1px Inner Outlines and Expanded Shadows" width="100%" /><br />
      <sub><strong>Godot 4.4.1 Vulkan <code>v1.5.4</code> <code>Path A Turbo</code> (<code>1-DC MultiMesh Swarm</code>)</strong> — <code>12</code> Articulated Dual-Material <code>SingleQuadFast</code> Heroes + <code>144</code>-Unit <code>1-DC</code> 3-Faction Trooper Swarm w/ <code>1 px</code> Inner Outlines &amp; Expanded Shadows</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="docs/media/v153_path_a_batch_showcase.png" alt="v1.5.3 Gate G22-PATH-A Live Vulkan — 100 Articulated Multi-Part Mech Walkers inside SpriteStackBatch2D (1 SubViewport, Tight Rects, 0 Leaked RIDs)" width="100%" /><br />
      <sub><strong>Godot 4.4.1 Vulkan <code>v1.5.3</code> Gate <code>G22-PATH-A</code> (<code>100</code> Articulated Units in <code>1</code> <code>SubViewport</code>)</strong> — <code>SpriteStackBatch2D</code> Multi-Part <code>mech_walker</code> Army w/ Independent Torso Aim, <code>Per-Slice Tight Rect</code>, Unified Shadows &amp; Crisp Outlines</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/media/v153_rts_debug_minimap.png" alt="v1.5.3 Gate G22-RTS-VK Live Vulkan — Autopilot Skirmish, Live Clickable Minimap, Economy Credits & Factory Build Queue (CombatDC=9, 9/9=3)" width="100%" /><br />
      <sub><strong>Godot 4.4.1 Vulkan <code>v1.5.3</code> Gate <code>G22-RTS-VK</code> Live Autopilot Skirmish (<code>CombatDC = 9</code>)</strong> — Pure-<code>int64</code> <code>RtsSkirmishAI</code>, Credits &amp; Active Factory Queue (<code>2/5</code>), Live Clickable Minimap, Twin Bridges &amp; FOW Shroud</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="docs/media/v152_g21_rts_diagnostic.png" alt="v1.5.2 Gate G21-VK Live Vulkan 1.4 312-Entity Twin-Bridge Combat 2x2 Diagnostic Sheet (14 DCs, 0 OBB Fallback, min_a=255)" width="100%" /><br />
      <sub><strong>Godot 4.4.1 Vulkan <code>v1.5.2</code> Gate <code>G21-VK</code> <code>312</code>-Entity Twin-Bridge Combat (<code>14</code> DCs, <code>0</code> OBB)</strong> — Tanks Crossing OVER Twin Spans While <code>hover_skiff</code> Fleets Cruise UNDER Both Arches, <code>10-bit</code> EntityID, <code>SHAC</code> Shadows &amp; <code>8/9</code> Reflections</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/media/v152_rts_template_showcase.png" alt="v1.5.2 Live Vulkan 1.4 RTS Starter Template Showcase (skirmish_valley.vsmap.json, Twin Bridges, IHES Pines, O(1) BUILD_GRID & 3D Shadowcasting FOW)" width="100%" /><br />
      <sub><strong>Godot 4.4.1 Vulkan <code>v1.5.2</code> RTS Starter Template (<code>skirmish_valley.vsmap.json</code>)</strong> — Pier-Abutted Twin Bridges, <code>IHES</code> Pine Trees, <code>O(1)</code> 128-bit <code>BUILD_GRID</code>, Holographic Blueprint &amp; 3D Shadowcasting FOW</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="docs/media/v150_ai_diagnostic_sheet.png" alt="v1.5.0 Live Vulkan 1.4 2x2 AI Diagnostic Sheet — Main (IHES/OPRT-8/VFX/SHAC/CH-BPP/GW-MBG/Mist/Caustics), EntityID, Continuous SHAC Height Ramp & 8/9 Reflections" width="100%" /><br />
      <sub><strong>Godot 4.4.1 Vulkan <code>v1.5.0</code> 2×2 AI Diagnostic Sheet</strong> — <code>IHES</code> Bent Pines (<code>IoU = 1.000</code> in EntityID), <code>VFX</code> Beam/Ring, Continuous <code>SHAC</code> Elevation Ramp &amp; <code>8/9</code> Bridge Reflection</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/media/v150_rts_template_showcase.png" alt="v1.5.0 Live Vulkan 1.4 RTS Starter Showcase — CH-BPP Penumbra, GW-MBG Bevels, MDF-HCR Glow Bleed, 6-FPS Shallow Caustics & Zero-Leak RG8 Fog of War" width="100%" /><br />
      <sub><strong>Godot 4.4.1 Vulkan <code>v1.5.0</code> Craft Showcase</strong> — <code>CH-BPP</code> Soft Tower Penumbra, <code>GW-MBG</code> Edge Catchlights, <code>MDF-HCR</code> Bleed, <code>6-FPS</code> Shallow Caustics &amp; Zero-Leak <code>RG8</code> FOW</sub>
    </td>
  </tr>
  <tr>
    <td align="center" colspan="2">
      <img src="docs/media/v150_filmstrip_6f.png" alt="v1.5.0 6-Frame Animated Filmstrip captured via rig.capture_filmstrip_png()" width="100%" /><br />
      <sub><strong><code>rig.capture_filmstrip_png()</code> 6-Frame Motion Strip (<code>100%</code> Opaque PNG)</strong> — Live <code>IHES</code> Elastic Tree Sway, Expanding <code>VoxelVfxDirector</code> Shockwave &amp; Beam, Gunship Traverse &amp; <code>SHAC</code> Shadows</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="docs/media/v150_destruction_bridge_lights.png" alt="v1.5.0 Live Vulkan 1.4 Destruction, Layered Bridge Arch & 2D-DDA Under-Bridge Hero PointLights with 5-Ray MDF-HCR Cavity Shading & CH-BPP" width="100%" /><br />
      <sub><strong>Godot 4.4.1 Vulkan <code>v1.5.0</code> Destruction, Bridges &amp; 2D-DDA Hero Lights</strong> — <code>5</code>-Ray <code>MDF-HCR</code> Carved Interior, Automatic <code>SHAC</code> Bridge Height, <code>CH-BPP</code> Penumbra &amp; Cyan Under-Bridge Light</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/media/g18_llm_diagnostic_sheet.png" alt="Gate G18-LLM Isolated Subagent 2x2 Diagnostic Sheet — Final, 10-bit EntityID, RG16F Shadow+ContactAO, and 8/9 Reflections" width="100%" /><br />
      <sub><strong><code>Gate G18-LLM</code> Isolated Subagent Mission (<code>0</code> SDK Edits, <code>13</code> DCs)</strong> — Built purely from <code>LLM_CONTRACT.md</code>: Final · <code>10-bit</code> EntityID · <code>RG16F</code> Shadows · <code>8/9</code> Bridge Reflection</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="docs/media/v14_infantry_mech_showcase.png" alt="v1.4.0 Live Vulkan 1.4 462-Unit Swarm Showcase — 300 Troopers, 12 Mech Walkers, 150 Vehicles, Contact AO & 8 Draw Calls" width="100%" /><br />
      <sub><strong>Godot 4.4.1 Vulkan 462-Unit Swarm</strong> — <code>300</code> Animated Troopers (<code>32 px</code> Tier), <code>12</code> Mech Walkers (<code>Hip Bobbing</code>), <code>150</code> Vehicles, <code>16×16</code> Tile-Binned Shadows + Contact AO &amp; <strong><code>8</code> Draw Calls</strong></sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/media/v131_battlefield_dusk_damage.png" alt="Live Vulkan 1.4 Dusk Torture Frame — 150 Units, 16 PointLights, Volumetric Damage, Smoke & 12 Draw Calls" width="100%" /><br />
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
# 1. Python suites: .vsvox codec/DF/CLI/SDK/Oklab + vsmap/1 + vsroster/1 (132-asset) + ST-AN + .aseprite + vscsg/2 + vsply/1 + 4-map dedup + sim-probe + Canvas2D/Scale2x/RigAudit + Web FX Lab + Track A/B + Unified 2D & WebGL2 Editor v279 (196 tests — zero pytest/httpx)
python3 -m unittest discover -s tests -p "test_*.py" -v

# 2. Node.js WebGL2 math, LRU, Handback, 6-DOF Recoil, Shadows, 9/9 Icons, Oklab & TLV ANIM/32px/SB parity (13 tests)
node --test tests/test_runtime_gl_math.mjs

# 3. JS syntax validation across all 22 runtime & modular frontend scripts + frozen line-budget invariants
for f in runtime/*.js frontend/*.js frontend/modules/*.js; do node --check "$f" || exit 1; done
test "$(wc -l < adapters/godot/voxel_path_b/LLM_CONTRACT.md)" -le 145
test "$(wc -l < skills/voxelstack-sprite-stacking/SKILL.md)" -le 145
test "$(wc -l < adapters/godot/vertical_slice/tests/verify_vertical_slice.gd)" -le 320

# 4. Godot 4.4.1 Vertical Slice & Drop-In SDK Modular Gates G1–G29 (full or targeted --gate=G29)
godot --headless --quit --path adapters/godot --script res://vertical_slice/tests/verify_vertical_slice.gd
godot --headless --quit --path adapters/godot --script res://vertical_slice/tests/verify_vertical_slice.gd -- --gate=G29

# 5. Godot 4.4.1 Live Vulkan Forward+ Modular Gates G1–G29 (10/10 RD GLSL 450, CombatDC<=18, 9/9<=4, ShdSB<=13/16, 0 leaked RIDs)
xvfb-run -a -s "-screen 0 1280x720x24" env GODOT_SILENCE_ROOT_WARNING=1 \
  godot --rendering-driver vulkan --audio-driver Dummy --path adapters/godot --script res://vertical_slice/tests/verify_vertical_slice.gd

# 6. Windowed 8x8 Wang-Bovik SSIM visual golden check (v142=0.994749, v143=0.999959 >= 0.992), deterministic sim-probe & Live Vulkan GPU benchmark profile
python3 scripts/verify_visual_golden.py --check
python3 cli.py sim-probe --factions vanguard,synapse,nomad --ticks 120 --json
xvfb-run -a -s "-screen 0 1280x720x24" env GODOT_SILENCE_ROOT_WARNING=1 \
  godot --rendering-driver vulkan --audio-driver Dummy --path adapters/godot --script res://../../scripts/benchmark_gpu_profile.gd
```

---

## Directory Structure

```text
sprite_stack_studio/
├── VERSION                                 # Single source of truth (1.6.1)
├── package.json                            # Zero-dep ESM package ("voxelstack-skills", v1.6.1, Node >= 18)
├── LICENSE                                 # MIT License
├── .agents/skills.json                     # Antigravity zero-duplication auto-discovery -> skills/
├── bin/
│   └── voxelstack-skills.mjs               # Zero-dep npx installer CLI (list, install, uninstall, doctor; 8 agents + all; 5 safety guards)
├── cli.py                                  # Headless CLI (22 subcommands): 4-view, import-vox/3d/slices (--watch), export-aseprite/spritesheet/path-a (--no-dedup, --scale2x-sizes)/single-html (--mode webgl2|canvas2d, --steps)/tileset/map-2d/terrain-2d, install-sdk (--with-template, --with-2d-template), build-csg, build-ply, author-check, refine-ref, look-round, validate-asset, generate/validate-map, build-roster, sim-probe, doc-route (--schema-json; 13 topics incl. skills)
├── server.py                               # FastAPI studio backend & legacy REST API (+ mounted /api/v2/* routers & /modules/*.js)
├── server_routers/                         # Modular FastAPI v2 routers (security.py [16 MiB streaming caps], csg_ref.py [+ ply/build, llm/author-check], maps_roster.py [+ maps/export-2d, maps/export-canvas2d, maps/load, maps/props], spritesheet.py [+ export/tileset])
├── frontend/                               # Studio Web UI (+ modules/: api_client, tab_csg_ref, tab_map_roster, tab_universal_export, track_b_editor_gl; sw.js voxelstack-shell-v279, 32 URLs)
├── skills/                                 # 5 progressive-disclosure Agent Skills (<= 140 lines each) + 11 references/*.md
│   ├── voxelstack-studio/                  # SKILL.md (101 lines) + references/{cli_command_map,verification_gates}.md
│   ├── voxelstack-sprite-stacking/         # SKILL.md (92 lines) + references/{vscsg2_reference,vsply1_reference,author_check_gates}.md
│   ├── voxelstack-2d-engine/               # SKILL.md (73 lines) + references/{unified_2d_api,vst2d_and_export}.md
│   ├── voxelstack-godot-path-b/            # SKILL.md (75 lines) + references/{path_b_runtime_and_vfx,rts_lockstep_and_factions}.md
│   └── voxelstack-maps-rosters-web/        # SKILL.md (78 lines) + references/{rest_api_v2,maps_rosters_webgl2}.md
├── engine/
│   ├── vsvox.py                            # Binary .vsvox (VSVX v1 + TLV ANIM) codec + build_vsvox_manifest (.vsvox.json) — 0 B core change
│   ├── ply_dsl.py                          # Pure-NumPy zero-eval vsply/1 declarative slice compiler + shared audit_rig_geometry() (FLOATING_PIVOT, GROUND_Z_DETACHED, SIBLING_REST_OVERLAP)
│   ├── spritesheet_exporter.py             # Universal multi-map DDA spritesheet + Godot 4.4 CanvasTexture .tres + loop-seam audit + dedup/Scale2x Path A exporter
│   ├── tileset_exporter.py                 # Track A voxel-baked 2D tileset (Wang 16/Blob 47, 5 biomes, Diffuse+Normal+Depth+AO) & vsmap/1 -> Godot 4.4 TileSet/TileMapLayer exporter
│   ├── html_exporter.py                    # Zero-CORS standalone file:// single-HTML viewer (WebGL2 + zero-WebGL Span-RLE Canvas2D turntable) + window.VoxelViewer
│   ├── map_builder.py                      # Deterministic Q22.10 multi-biome/multi-layer vsmap/1 generator & converged Q10-FIM validator
│   ├── roster_builder.py                   # Multi-source vsroster/1 130+-asset match_partitioned builder, match_manifests/*.json, validate_vsvox_file() + diagnostics & 1:1 Dual-Atlas LRU
│   ├── aseprite_importer.py                # Pure-Python lossless native .aseprite reader & writer (@meta, @material, RGBA/Indexed, Frame-0 Tags, Linked Cels)
│   ├── slice_importer.py                   # Unified .aseprite / Path A (z_remap_lut, export_scale, attach/socket_deltas) / PNG strip -> .vsvox compiler (Modes A/B/C + --watch)
│   ├── maps.py                             # ST-AN structure-tensor anisotropic voxel normals + 3D AO + PBR map baker
│   ├── distance_field.py                   # Exact 3D Chebyshev L∞ distance field (0 error vs brute force)
│   ├── materials.py, palette.py            # 16-entry MaterialLUT + octahedral normal codec + sRGB <-> Oklab NumPy LUTs
│   ├── csg_voxel.py, kitbash.py            # vscsg/1–vscsg/2 (smooth_blend) + 5 BODY_PLANS + Oklab surface patterning + 6 kitbash_* macros + clips[]
│   ├── inverse_ref.py                      # Mode Grid-Snap, Look-Round 6-Pass Strip (5-metric + 28°/42.8° angle audit), vsply/1 + vscsg OBB 3D DDA, fitting & de-lighting
│   ├── splitter.py                         # Articulated part splitting + solid-hull direct_contact roof inpainting
│   ├── pipeline.py, vox_importer.py, ...   # 4-view, MagicaVoxel .vox, and 3D .glb voxelization pipelines
│   └── exporter.py                         # Dual Path A + Path B bundle & manifest exporter (+ 4-map composite dedup_slices, z_remap_lut & Per-Slice Tight Rects)
├── runtime/
│   ├── path_b_demo.html                    # Interactive Path B WebGL2 150-unit RTS Showcase
│   ├── runtime_demo.html                   # Interactive Path A Canvas2D Sprite-Stack Sandbox
│   ├── voxel_gl_runtime.js                 # WebGL2 Path B engine (Impostor + OBB + Shadows + 9/9 Icons + viewRelative PointLights)
│   ├── voxel_atlas_lru.js, vsvox_loader.js # Bucketed Fixed-Tile Slabs LRU + binary .vsvox JS decoder
│   ├── sprite_stack_runtime.js             # Path A Canvas2D runtime (+ zRemapLut deduplicated atlas support)
│   └── shaders/                            # GLSL ES 3.00 DDA & Impostor (+ #1 Metallic/Blinn-Phong Specular), Shadow, Outline, Bloom, Icon shaders
├── adapters/godot/
│   ├── project.godot                       # Ready-to-open Godot 4.3+/4.4+ Vertical Slice project
│   ├── README_GODOT4.md                    # Bilingual (EN/AR) Godot 4 Path A & Path B integration guide
│   ├── SpriteStack2D.gd, SpriteStackBatch2D.gd, SpriteStackAngleCache2D.gd, sprite_stack.gdshader, sprite_stack_fast.gdshader # Path A+ / Turbo (SingleQuadFast FX, 12-bit slice_lut_tex, 1-DC MultiMesh Swarm, terrain_occlude_z_vox, lazy 1-Quad AngleCache)
│   ├── VoxelTerrainCanvas2D.gd, voxel_terrain_canvas2d.gdshader # Track B unified 2D voxel-like terrain (1 DC, <= 256 KB VRAM: 249,418 B, u_point_lights[16], fow_tex + 2-bit 256² tread_tex + u_tactical_rings[16], 2-level height pyramid, sync_batch_2d)
│   ├── template_2d/                        # Playable 2D-Native starter template (Game2DStarterScene.tscn, Game2DController, Game2DCameraRig, Game2DHud + 3 pre-baked Path A assets)
│   ├── rts_template/                       # Shippable 3-faction pure-int64 RTS starter (data/factions_v1.json, RtsFactionDB, RtsMatchAssetLoader, RtsAtmosphereDirector, RtsHeroLightPool, RtsStarterScene, RtsGameRoot, RtsUnitSim, RtsFlowField, RtsCommandJournal, RtsSkirmishAI, RtsAudioBus, RtsDebugOverlay, RtsHud, maps/skirmish_valley.vsmap.json)
│   ├── voxel_path_b/                       # Self-contained Drop-In Godot 4.3+ Path B SDK! (0 B modified in v1.6.0)
│   │   ├── LLM_CONTRACT.md                 # Concise (143 <= 145 lines) LLM-ready SDK spec & hard invariants (verified by Gate G18-LLM)
│   │   ├── VoxelViewportRig.gd             # 0-Frame HDR EntityID + Texel-Snapped Sharp-Bilinear + Split-Center Trauma + 4-Inner-Corner FOW + VFX/Decals/Carve/Pick + 2x2 QA Sheet + capture_filmstrip_png()
│   │   ├── VoxelWorldBatch3D.gd            # Hybrid Impostor/OBB/Icon + OPRT-8 (±8°) + CNS-384 + 16-Face IHES + 10-bit EntityID + 1024x2 FX LUT + Hero PointLights + Clips/Prewarm/Reload
│   │   ├── VoxelVfxDirector.gd             # Opt-in LUT-free 1-shader MultiMesh VFX director (<= 2 DCs, sleep-safe born flash, two-sided Beam & 8-ray Shockwave FOW clipping)
│   │   ├── VoxelPostFXCompositor.gd        # POST_TRANSPARENT odd-exact textureGather Bilateral Bloom (32 B PC, 3 bindings, 0 leaked RIDs)
│   │   ├── VoxelOutlineCompositor.gd       # POST_OPAQUE single-pass OS-HAO (r=3) + OSCS + OPED + #4B Mist + 13-bit Depth-Guarded Outlines (112 B PC, 5 bindings)
│   │   ├── VoxelFogOfWar.gd                # Maphack-proof 128x128 RG8 Fog of War + set_vision_masks() 3D Shadowcasting sync
│   │   ├── VoxelDestructibleVolume.gd      # Copy-on-First-Carve RGBA8 voxel destruction + < 1.1 ms Brick-Graph BFS structural collapse + FOW-guarded particles
│   │   ├── VoxelEnvironmentModule.gd       # Optional Living Battlefield: Water 8/9 Refl, Waves, 8x8 Grass, GPU Particles, Split-Center Lockstep & clear_runtime_fx()
│   │   ├── VoxelDebrisRig.gd               # Lockstep 6-DOF Detached Turrets & Collapsed Islands + Ref-Counted Wreck Cover + River Splashes
│   │   ├── VoxelRDComputeBaker.gd + rd/    # 10 GLSL 450 Compute Shaders (BrickCarve, Impostor+MDF-HCR, Signed-R8 Shadow, s_quads[1024] SHAC Compose, EnvSurf, EnvWave, Particles, Outline+OS-HAO, BloomDown, PostFX)
│   │   ├── VoxelAtlasLRU.gd, VoxelHandbackController.gd, VsvoxLoader.gd
│   │   ├── HeightMapTerrain.gd, terrain_pixel.gdshader, ChassisSpringODE.gd # Q22.10 vsmap/1 load/save, 4:1 Clipmap, Layered Bridges, 256^2 R16F Blocker, CH-BPP, Multi-Biome & Minimap
│   │   └── *.gdshader                      # Impostor, Ray-March, EntityID, Strategic Icon, Unified VFX, Water (+ #3 Caustics), Grass, Particle (+ HDR Sparks)
│   └── vertical_slice/                     # Reference Physical RTS Vertical Slice + DemoTerrain2DScene.tscn + 8 core + 30 unique 3-faction .vsvox assets + Modular Gates G1–G29 (verify_vertical_slice.gd, gates_*.gd, verify_g21_rts.gd .. verify_g29_v160.gd, run_sim_probe.gd)
├── scripts/
│   ├── build_vertical_slice_assets.py      # Reproducible generator for all 8 Vertical Slice .vsvox assets
│   ├── verify_visual_golden.py             # Pure-NumPy windowed 8x8 Wang-Bovik SSIM visual golden regression runner
│   └── benchmark_gpu_profile.gd            # Live Vulkan GPU pass timing & DC budget profiler
├── docs/
│   ├── AI_MODEL_BUILDER_CONTRACT.md        # Synced (193 lines) LLM contract for vscsg/1–vscsg/2 + 16/16 MaterialLUT + kitbash_* + validate-asset + VFX recipes
│   ├── VOXEL_ENGINE_DEVELOPMENT_PLAN.md    # Frozen mathematical & hardware architecture specification
│   └── media/                              # README showcase GIFs & live Vulkan v1.5.0–v1.6.0 screenshots
└── tests/                                  # Python (196 tests), Node.js (13 tests) & Golden PNG baselines (tests/golden/)
```

---

## Versioning Policy

- **`v1.x.y`** — Production Dual-Mode (`Path A + Path B`) releases (`VERSION` is the single source of truth loaded by `engine.APP_VERSION`, `server.py`, and `cli.py`).
- See [adapters/godot/README_GODOT4.md](adapters/godot/README_GODOT4.md), [adapters/godot/voxel_path_b/LLM_CONTRACT.md](adapters/godot/voxel_path_b/LLM_CONTRACT.md), and [docs/AI_MODEL_BUILDER_CONTRACT.md](docs/AI_MODEL_BUILDER_CONTRACT.md) for integration contracts.
