# VoxelStack Studio v1.2.1

A portable, zero-framework **Dual-Mode 2.5D Sprite-Stacking & True-Voxel RTS Engine Studio** (`Path A` PNG Sprite-Stacking + `Path B` `.vsvox` Hybrid GPU Impostor / 6-DOF 3D SDF Ray-Marching) with a **Drop-In, AI-Native Godot 4.3+ RD Compute SDK** and **WebGL2 Reference Runtime**.

Convert **4-view orthographic sprite sheets** (`TOP | SIDE | FRONT | BACK`), **MagicaVoxel `.vox` files**, or **Sculta 3D `.glb` bundles** into either classic sprite-stack atlases (`Path A`) or compact binary **`.vsvox` v1** voxel volumes (`Path B`) with exact Chebyshev $L_\infty$ distance fields, `2×RGBA8` View-Relative LRU Impostors, `6-DOF` articulated ray-marching, unified sun-relative surface-voxel shadows, depth-directed `EntityID` pixel outlines, ground-plane texel-snapped camera presentation, and `9/9` Strategic Zoom Icon Melt.

---

## Two Production Rendering Paths

| Feature | **Path A — Sprite-Stacking** (`SpriteStack2D` / Canvas2D) | **Path B — `.vsvox` Hybrid Voxel Engine** (`Godot 4.3+ RD Compute` & `WebGL2`) |
| :--- | :--- | :--- |
| **Asset Format** | `metadata.json` v3.0 + `C·N·E·T` PNG slice atlases | Binary `.vsvox` v1 (`RG8/RGBA8` `Grid3D` + `SkinTable` + `df_zlib/grid_zlib`) + anti-hallucination `<asset>.vsvox.json` manifest |
| **Primary Runtime** | `runtime/sprite_stack_runtime.js`, `adapters/godot/SpriteStack2D.gd` | `adapters/godot/voxel_path_b/` (Drop-In SDK), `runtime/voxel_gl_runtime.js` (WebGL2) |
| **Rendering Architecture** | Stacked 2D slice layers + lazy angle cache | **Bucketed `2048²` LRU Impostor Atlas** (`1` instanced draw/page) + **Strict Single-Axis 3D DDA + Exact $L_\infty$ Jump** (`1` instanced OBB draw/part type) |
| **Articulation & Physics** | Z-yaw + pre-baked X/Y frames | Full **6-DOF Quaternion Hierarchy** (`hull -> turret -> gun`), Gate 4.1 barrel recoil, **Closed-Form Exact `ChassisSpringODE`** (`20 / 60 / 144 Hz` cross-FPS determinism, `Squat & Dive`, monotonic Lyapunov `Spring Sleep`, `80%` Zero-Gimbal Gyro-Stabilizer) |
| **Shadows, Outlines & Pixel Purity** | Directional projected ground shadow | **Sun-Relative `R8` Surface-Voxel Shadow Atlas** (`0%` camera-turn invalidation) -> unified `RG16F/RG8` MAX shadow mask (`+Z_w·k_throw`), **0-Frame Linear HDR `7-bit Slot + 1-bit Select` Depth-Directed Outlines** (crisp borders inside multi-selected squads, `0` front-unit eating), & **Ground-Plane Texel-Snapped Camera + Sharp-Bilinear AA** (`0%` pixel/shadow swim) |
| **Strategic Zoom (`9/9`)** | — | Smooth `0.32 s` dissolve (`0.42/0.48` hysteresis) -> **`0` voxel parts drawn, `150–400` units in `1` Instanced Icon Draw Call (`<= 4` total DCs, `0` new LRU bakes)** |
| **AI-Native SDK & Large Loads (`V8`)** | Instant PNG decode | `128×128×96` RG8 building loads in **`< 5 ms`** via C++ `zlib` (zero `GDExtension`), `123`-line **`LLM_CONTRACT.md`**, warn-once self-repairing diagnostics, & closed-loop **`rig.run_scene_audit()`** |

---

## Quick Start

### 1. Launch the Portable Web Studio (WYSIWYG Baker + Live Path B Lab)
```bash
pip install -r requirements.txt
uvicorn server:app --host 127.0.0.1 --port 8765
```
Open `http://127.0.0.1:8765` (Arabic RTL / English LTR toggle), or launch the standalone WebGL2 Path B Lab at `http://127.0.0.1:8765/path_b_demo.html`.

### 2. Install the Godot 4.3+ Drop-In SDK into Your Game Project (LLM-Ready!)
```bash
python3 cli.py install-sdk --out ../my_rts_game/addons/voxel_path_b --clean
```
This copies the clean, self-contained `voxel_path_b/` SDK (`0` hardcoded `res://` paths — including `VoxelViewportRig.gd`, `VoxelWorldBatch3D.gd`, `VoxelRDComputeBaker.gd`, `rd/*.glsl`, `HeightMapTerrain.gd`, `ChassisSpringODE.gd`, and the `123`-line **`LLM_CONTRACT.md`**) and prints the 2-line `AGENTS.md` pointer for AI coding agents. Verify any generated Godot project headlessly (compilation + 3 live `_physics_process`/`render_frame` frames + `rig.run_scene_audit()`) with:
```bash
godot --headless --quit-after 3 --path ../my_rts_game
```

### 3. Convert MagicaVoxel `.vox` or 3D `.glb` Assets to `.vsvox` + `.vsvox.json`
```bash
# Single .vox file or batch directory -> .vsvox + anti-hallucination .vsvox.json manifest
python3 cli.py import-vox path/to/tank.vox --out ../my_rts_game/assets --preset armor

# Sculta multi-part 3D .glb bundle -> .vsvox + .vsvox.json
python3 cli.py import-3d path/to/glb_bundle --out ../my_rts_game/assets --preset armor --format vsvox

# Classic 4-view orthographic sprite sheet -> Dual Path A + Path B export
python3 cli.py --input views.png --preset defense --out ./out --format dual
```

### 4. Run the Godot 4.3+ Physical RTS Vertical Slice & Verification Gates (`G1–G8`)
```bash
# Open interactive Vertical Slice in Godot 4.3+ / 4.4+
godot --path adapters/godot

# Run automated verification suite (G1–G8) headlessly (or without --quit on Vulkan for live G8-VK HDR + depth-seam checks)
godot --headless --quit --path adapters/godot --script res://vertical_slice/tests/verify_vertical_slice.gd

# Run Python (.vsvox + CLI + isolated `--headless --quit-after 3` SDK audit) & Node (WebGL2 math + 9/9 Icon Melt) suites
python3 -m unittest tests/test_vsvox_contract.py -v
node --test tests/test_runtime_gl_math.mjs
```

---

## Live Studio Visual Showcase

<table>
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

## Directory Structure

```text
sprite_stack_studio/
├── VERSION                                 # Single source of truth (1.2.1)
├── cli.py                                  # Headless baker: 4-view, import-vox, import-3d, install-sdk
├── server.py                               # FastAPI studio backend & REST API (/api/vsvox, batch, projects)
├── engine/
│   ├── vsvox.py                            # Binary .vsvox v1 codec + build_vsvox_manifest (.vsvox.json)
│   ├── distance_field.py                   # Exact 3D Chebyshev L∞ distance field (0 error vs brute force)
│   ├── materials.py                        # 16-entry MaterialLUT + octahedral 8+8-bit normal encoding
│   ├── pipeline.py, vox_importer.py, ...   # 4-view, MagicaVoxel .vox, and 3D .glb voxelization pipelines
│   └── exporter.py                         # Dual Path A + Path B bundle & manifest exporter
├── runtime/
│   ├── voxel_gl_runtime.js                 # WebGL2 Path B engine (Impostor + OBB + Shadows + 9/9 Icons)
│   ├── voxel_atlas_lru.js, vsvox_loader.js # Bucketed Fixed-Tile Slabs LRU + binary .vsvox JS decoder
│   ├── sprite_stack_runtime.js             # Path A Canvas2D runtime
│   └── shaders/                            # GLSL ES 3.00 DDA, Impostor, Shadow, Outline, Bloom, Icon shaders
├── adapters/godot/
│   ├── project.godot                       # Ready-to-open Godot 4.3+/4.4+ Vertical Slice project
│   ├── README_GODOT4.md                    # Bilingual (EN/AR) Godot 4 Path A & Path B integration guide
│   ├── SpriteStack2D.gd, sprite_stack.gdshader # Path A 2D sprite-stack adapter
│   ├── voxel_path_b/                       # Self-contained Drop-In Godot 4.3+ Path B SDK!
│   │   ├── LLM_CONTRACT.md                 # Concise (<=150 lines) LLM-ready SDK spec & hard invariants
│   │   ├── VoxelViewportRig.gd             # 0-Frame HDR EntityID + Texel-Snapped Sharp-Bilinear + Picking + Pan + Audit
│   │   ├── VoxelWorldBatch3D.gd            # Hybrid Impostor/OBB/Icon + Lazy 7-bit EntityID + Sockets + Warn-Once Diagnostics
│   │   ├── VoxelRDComputeBaker.gd + rd/    # GLSL 450 RD Compute Baker (2×RGBA8, R8 Shadows, RG16F Mask, Depth Outline)
│   │   ├── VoxelOutlineCompositor.gd       # 1-DC Depth-Directed EntityID CompositorEffect (0 front-unit eating)
│   │   ├── VoxelAtlasLRU.gd, VoxelHandbackController.gd, VsvoxLoader.gd
│   │   ├── HeightMapTerrain.gd, terrain_pixel.gdshader, ChassisSpringODE.gd
│   │   └── *.gdshader                      # Impostor, Ray-March, EntityID, Strategic Icon shaders
│   └── vertical_slice/                     # Reference Physical RTS Vertical Slice + Gates G1–G8 tests
├── docs/VOXEL_ENGINE_DEVELOPMENT_PLAN.md   # Frozen mathematical & hardware architecture specification
└── tests/                                  # Automated Python (V1/V2/V8/CLI/SDK) & Node (V1/V3–V6/4A) tests
```

---

## Versioning Policy

- **`v1.x.y`** — Production Dual-Mode (`Path A + Path B`) releases (`VERSION` is the single source of truth loaded by `engine.APP_VERSION`, `server.py`, and `cli.py`).
- See [adapters/godot/README_GODOT4.md](adapters/godot/README_GODOT4.md) and [adapters/godot/voxel_path_b/LLM_CONTRACT.md](adapters/godot/voxel_path_b/LLM_CONTRACT.md) for Godot 4 integration details.
