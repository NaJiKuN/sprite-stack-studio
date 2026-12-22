# VoxelStack Studio v0.01

A portable, zero-framework **WYSIWYG 2.5D Sprite-Stacking Studio, PBR Slice Baker & RTS Runtime Kit** for isometric / top-down 2D games (buildings, turrets, armor, infantry, aircraft, naval units, and props).

Convert **4-view orthographic sprite sheets** (`TOP | SIDE | FRONT | BACK`), **MagicaVoxel `.vox` files**, or **Sculta 3D `.glb` bundles** into crisp, articulated multi-layer sprite-stack atlases with Gaussian SDF normals, voxel AO, emissive & team-color masks (`C·N·E·T`), Oklab palette lock, direct Z-slice pixel touch-up, GPU-safe grid atlases, a zero-dependency ES6 runtime, and a Godot 4.2+ adapter.

---

## Live Demos & Visual Showcase

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/media/demo_turntable_modes.gif" alt="360° Sprite-Stack Turntable, PBR Maps and Exploded Z-Slices (Ironclad MBT Tank)" width="100%" /><br />
      <sub><strong>360° Turntable · Shaded / Normal / Emissive · Exploded Z-Slices</strong> (<em>Ironclad MBT Tank</em>)</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/media/demo_rts_runtime.gif" alt="Standalone RTS Runtime Sandbox — Hybrid Sorting, Recoil and Re-stack" width="100%" /><br />
      <sub><strong>Standalone RTS Runtime · Hybrid Depth Sorting · Recoil · Re-stack</strong></sub>
    </td>
  </tr>
</table>

### Desktop Workspace — 4-View Orthographic Strip, `Z-Stack Rail`, Cross-View `Z-Line` & `1:1` In-Game PiP
<p align="center">
  <img src="docs/media/studio_desktop_overview.png" alt="VoxelStack Studio Desktop Overview — Titan Mech Foundry with 4-View Inspector, Z-Stack Rail and 1:1 PiP" width="100%" /><br />
  <sub><strong>Titan Mech Foundry</strong> — 44-slice <code>1.0×</code> bake with open steel gantry arch, <code>Cross-View Z-Line</code> &amp; <code>1:1</code> Desert PiP</sub>
</p>

### Direct Z-Slice Touch-Up & Live Atlas Inspector (`C·N·E·T`)
<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/media/studio_slice_touchup.png" alt="Z-Slice Touch-Up Studio with Onion Skin, TOP Ghost and Live 3D Preview" width="100%" /><br />
      <sub><strong>Z-Slice Touch-Up Studio</strong> — Slice <code>Z 24/40</code> with Onion Skin, <code>TOP 20%</code> ghost &amp; live 3D preview</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/media/studio_atlas_inspector.png" alt="Live C·N·E·T Atlas Sheet Inspector with Grid, Padding and VRAM Telemetry" width="100%" /><br />
      <sub><strong>Live Atlas Sheet Inspector</strong> — <code>9×5 (40/45)</code> <code>C·N·E·T</code> grid, <code>1px</code> padding &amp; VRAM telemetry</sub>
    </td>
  </tr>
</table>

### Bilingual Arabic (RTL) / English (LTR) Mobile PWA
<p align="center">
  <img src="docs/media/studio_mobile_rtl.png" alt="VoxelStack Studio Mobile PWA in Arabic RTL — Nova Plasma Reactor with Z-Stack Rail and 1-Tap Map Pill" width="280" /><br />
  <sub><strong>Mobile-First Viewport (Arabic RTL)</strong> — <em>Nova Plasma Reactor</em> with vertical <code>Z-Stack Rail</code> &amp; 1-tap map pill</sub>
</p>

---

## Versioning Policy

- **`v0.01`, `v0.02`, …** — Incremental releases, new tools, UX improvements, and bug fixes.
- **`v1.00`, `v2.00`, …** — Major architectural milestones or breaking changes.
- Single source of truth: [`VERSION`](VERSION) (loaded by `engine.APP_VERSION`, `server.py`, and `cli.py`).

---

## Quick Start (Portable Local Studio)

### Linux / macOS
```bash
chmod +x start.sh
./start.sh
```

### Windows
Double-click `start.bat` or run in Command Prompt:
```bat
start.bat
```

### Manual Launch
```bash
pip install -r requirements.txt
uvicorn server:app --host 127.0.0.1 --port 8765
```
Open `http://127.0.0.1:8765` in your browser (or open the interactive RTS runtime sandbox at `http://127.0.0.1:8765/runtime/runtime_demo.html`). The web studio runs in **Arabic (RTL)** by default with an instant **AR / EN** toggle, full **Desktop + Mobile PWA** support, and installable fullscreen mode.

---

## Key Capabilities (`v0.01`)

### Multi-Source Input & Smart Pre-Flight
- **4-View Orthographic Sheets (`TOP | SIDE | FRONT | BACK`)**: Automatic connected-component extraction, border background cleaning, elevation-only sky-hole cleaning (preserves TOP decals), `SIDE` nose direction toggle, Auto-Align `FRONT`/`BACK` X-shift, and per-view integer `(dx, dy)` nudges.
- **Direct 3D & Voxel Imports**: Native MagicaVoxel `.vox` importer (`engine/vox_importer.py`) and Sculta 3D `.glb` multi-part bundle voxelizer (`engine/mesh_voxelizer.py`).
- **Smart Draft Mode**: Automatically previews large assets (`W > 112px`) at `0.5×` for sub-150ms iteration while keeping small units at `1.0×` and storing all masks, parts, sockets, and slice patches in canonical coordinates.

### Voxel Carving, Precision Masking & PBR Atlases
- **Visual-Hull + Photo-Hull & Cavity Carving**: Local-contrast dark-faction safe cavity suggestions, `Relief Depth` carving, explicit `Through` (Red) cuts that respect manual `Lock Solid` (Green) without being blocked by automatic `Thin-Feature Protection`, plus `Rounding`, `Bevel`, `L/R Symmetry`, and `Hollowing`.
- **Precision RTS Masking Suite**: Brush, Oklab Magic Wand (live tolerance re-tuning), pure-byte Rectangle, `0°/45°/90°` snapped Polygon, and independent `L/R` mirror toggle.
- **Target Footprint & Oklab Palette Lock**: Presets (`32px–128px+` or custom) that rescale footprint and Z-slice density together, plus zero-dither perceptual Oklab palette quantization (exempting emissive & team channels).
- **Visibility-Aware `C·N·E·T` Baking**: First-hit camera ray color projection, Gaussian SDF normals (`OpenGL +Y` / `DirectX -Y`), voxel AO, AO-exempt emissive maps, faction team-color masks, contact-footprint under-cut inpainting, and GPU-safe Auto-Grid atlases (`<= 4096×4096`).

### Multi-Layer Assembly, Articulation, Sockets & Kitbash
- **Unified Layer Stack (`Parent-Child` + `canonical_dz`)**: Combine independent models (e.g., tank hull + turret, helicopter hull + top rotor + tail rotor) with locked vertical slice density (`canonical_dz`) to prevent mixels or vertical stretching.
- **Custom Z & Multi-Frame X/Y Motion**: Single-frame live Z-axis rotation plus isotropic inverse-mapped `X/Y` multi-frame baking (`symmetry_period` halving VRAM for symmetric rotors/blades), with ancestor-aware local-anchor depth sorting.
- **3D Sockets, Stateless Recoil & VFX**: Attach `muzzle`, `exhaust`, `smoke`, and `light` hardpoints in `1.0×` parent-relative coordinates (`offset_1x_px`, `z_1x_px`), preview directional recoil and muzzle flash in 3D, and project exact screen positions + `Ray-AABB` occlusion identically in the studio and runtime.
- **Duplicate / Mirror X & Persistent Kitbash Library**: Mirror sub-layers cleanly and save/insert reusable sub-assemblies (`layer + pivot + sockets + recoil`) directly from the Parts quick tab.

### Tomographic Inspection & Direct Z-Slice Touch-Up
- **Viewport-First Neutral Graphite UI**: Resizable desktop splitters, dockable Shading & Overlays panels, unified playback bar (`Build/Demolish`, `Explode/Spread`, `Auto-Motion`, `Fire`/`Burst`), and tabbed mobile drawer keeping `>= 62%` live 3D viewport.
- **Signature Vertical `Z-Stack Rail` + Cross-View `Z-Line`**: Drag across Z-slices on the 3D viewport while seeing the synchronized slice cut line across `SIDE`, `FRONT`, and `BACK`.
- **`1:1` In-Game Truth PiP, `8/16-Dir` Snap, Live Atlas Inspector & Hold `A/B`**: Inspect real-size silhouette readability over RTS terrain, snap camera yaw to `8/16` tactical directions, inspect baked `C·N·E·T` atlas sheets with padding/occupancy stats, and hold `A/B` for instant before/after comparison.
- **Z-Slice Touch-Up Studio (`slice_editor.js` + `engine/slice_patch.py`)**: Edit individual Z-slices directly on server-truth raw occupancy & unlit color with `Onion Skin` (`z-1` / `z+1`), `TOP` ghost reference, hollow/1px-wall guard, `Q/E` flipbook navigation, idempotent Row-RLE storage in `.ssproj`, bidirectional Z-count rescaling, and non-silent `preflight_sig` drift detection.

### Zero-Dependency Runtimes & Game Engine Adapters
- **ES6 Web/Canvas2D Runtime (`runtime/sprite_stack_runtime.js`)**: Low-res `1:1` integer pixel buffer, post-stack `4n`/`8n` silhouette outline, lazy per-part angle cache, live `Re-stack` build/demolish + progressive reveal, hybrid `pos_y` / `iso_footprint` sorting, stateless per-unit `unitState` recoil, and standalone interactive demo (`runtime/runtime_demo.html`).
- **Godot 4.2+ Adapter (`adapters/godot/`)**: Drop-in `SpriteStack2D.gd` `@tool` node and `sprite_stack.gdshader` supporting normal-map sun, emissive glow, team-color swap, GPU Oklab palette lock, and directional ground shadows.

---

## Directory Structure

```text
sprite_stack_studio/
├── VERSION                      # Single source of truth for application version (0.01)
├── server.py                    # FastAPI backend, REST API, LRU raw-slice & preview caches, batch jobs
├── cli.py                       # Headless single-asset, batch folder, and Sculta 3D GLB baker
├── requirements.txt             # Minimal Python dependencies (NumPy, Pillow, FastAPI, Uvicorn)
├── start.sh / start.bat         # Portable Linux/macOS and Windows launchers
├── engine/                      # Vectorized NumPy voxel carving, PBR baking & atlas packing
│   ├── types.py                 # Shared data contracts (ViewBundle, VoxelVolume, PartRegion, BakedPart)
│   ├── presets.py               # 9 RTS category presets, custom user presets, faction chips & quick splits
│   ├── preflight.py             # 4-view extraction, BG/sky cleaning, Auto-Align F/B, Smart Draft scaling
│   ├── cavity.py                # Local-contrast cavity suggester & relief/through/lock carver
│   ├── carver.py                # Visual-hull & Photo-Hull carver, thin protection, rounding & hollowing
│   ├── slice_patch.py           # Idempotent Row-RLE Z-slice touch-up patches, preflight_sig & color diffusion
│   ├── maps.py                  # Gaussian SDF normals, visibility-aware albedo, AO, emissive & team masks
│   ├── palette.py               # Perceptual Oklab palette extraction & zero-dither locking
│   ├── splitter.py              # Composite Cylinder+Box 3D split, contact-footprint inpaint & tight crop
│   ├── rotator.py               # Isotropic inverse-mapped X/Y multi-frame voxel rotator
│   ├── kitbash.py               # Persistent reusable Kitbash part library storage
│   ├── vox_importer.py          # Native MagicaVoxel (.vox) parser & importer
│   ├── mesh_voxelizer.py        # Direct GLB/OBJ & Sculta 3D multi-part mesh voxelizer
│   ├── exporter.py              # GPU-safe Auto-Grid atlas packer, VRAM telemetry, sockets & runtime bundler
│   ├── project.py               # Strict two-layer .ssproj serializer (pipeline_preset + asset_overrides)
│   ├── batch.py                 # Isolated multi-asset batch baker
│   └── pipeline.py              # Unified end-to-end 4-view, .vox, Sculta 3D & multi-layer orchestrator
├── frontend/                    # Vanilla HTML5/CSS/ES6 Bilingual Studio UI + PWA
│   ├── index.html / styles.css  # Neutral Graphite viewport-first studio layout (Desktop + Mobile)
│   ├── app.js                   # Main studio controller, history/undo, layers, sockets & preset workflows
│   ├── viewer3d.js              # 360° 1:1 pixel-buffer viewport, Z-Stack Rail, 1:1 PiP & VFX preview
│   ├── editor4view.js           # 4-view inspector, cross-view Z-line & precision RTS masking canvas
│   ├── slice_editor.js          # Standalone Z-Slice Touch-Up modal (Onion Skin, unlit eyedropper, RLE)
│   ├── atlas_inspector.js       # Live C·N·E·T atlas sheet inspector
│   ├── desktop_ux_module.js     # Dockable panels, splitters & contextual keyboard shortcuts
│   ├── footprint_module.js      # Target Footprint controller
│   ├── palette_module.js        # Oklab Palette Lock UI controller
│   ├── kitbash_module.js        # Duplicate / Mirror X & Kitbash UI controller
│   ├── i18n.js                  # Bilingual Arabic (RTL) / English (LTR) dictionary
│   └── sw.js / manifest.webmanifest / icons/  # Installable PWA shell
├── runtime/                     # Zero-dependency ES6 RTS Runtime Reference Kit
│   ├── sprite_stack_runtime.js  # Shared transform/socket/recoil math, outline, angle cache & depth sorter
│   └── runtime_demo.html        # Standalone interactive RTS terrain & multi-unit runtime sandbox
├── adapters/godot/              # Godot 4.2+ SpriteStack2D node, PBR Oklab shader & setup guide
├── docs/media/                  # README showcase screenshots & animated GIF demos
└── tests/                       # Automated verification tests (e.g. test_slice_patch_v31a.py)
```

---

## CLI Usage

```bash
# Show version or list built-in presets
python3 cli.py --version
python3 cli.py --list-presets

# Single-asset bake (with optional .ssproj and ZIP)
python3 cli.py \
  --input views.png \
  --preset defense \
  --project ./projects/asset.ssproj \
  --out ./exports/asset_out \
  --zip

# Batch folder bake
python3 cli.py \
  --batch-dir ./sheets_dir \
  --preset building \
  --projects-dir ./projects \
  --out ./exports/batch_out \
  --zip

# Direct Sculta 3D GLB bundle bake
python3 cli.py import-3d ./sculta_bundle_dir --preset armor --out ./exports/sculta_out --zip
```

---

## REST API Summary

| Method | Endpoint | Purpose |
| :--- | :--- | :--- |
| `GET` | `/api/health` | Runtime health, app version (`v0.01`), NumPy version, library count |
| `GET/POST/DELETE` | `/api/presets`, `/api/presets/custom`, `/api/presets/default` | Built-in & custom presets, default preset, faction chips, quick splits |
| `GET/POST/DELETE` | `/api/kitbash` | Persistent reusable Kitbash sub-assemblies |
| `GET/POST/DELETE` | `/api/palettes`, `/api/palettes/custom`, `/api/palettes/extract` | Oklab palettes and automatic palette extraction |
| `GET` | `/api/library`, `/api/asset-image` | Asset library listing and safe image serving |
| `POST` | `/api/upload`, `/api/upload-layer`, `/api/import-sculta-bundle` | Upload 4-view sheets, `.vox` files, extra layers, or Sculta 3D bundles |
| `POST` | `/api/inspect-views`, `/api/auto-align`, `/api/suggest-cavity`, `/api/auto-fit-split` | Pre-Flight 4-view inspection, alignment, cavity suggestion & auto-split |
| `POST` | `/api/build-preview` (`/api/preview`) | Build draft/full preview atlases (LRU-cached) and issue `build_token` |
| `POST` | `/api/raw-slice-bundle`, `/api/slice-patch/resolve` | Server-truth raw Z-slice PNGs (`lit` + `unlit`) & `preflight_sig` patch resolution |
| `POST` | `/api/export`, `/api/batch`, `GET /api/batch/{job_id}` | Full `1.0×` production export (`C·N·E·T`, `metadata.json`, runtime) & batch jobs |
| `POST/GET` | `/api/project/save`, `/api/project/list`, `/api/project/load/{asset_id}` | Two-layer `.ssproj` persistence |
| `GET` | `/api/download-export/{filename}`, `/api/download-studio-zip`, `/runtime/{filename}` | Export downloads, portable studio ZIP & runtime kit serving |

### Standardized 2D Mask PNG RGBA Encoding
All brush masks are exchanged as canonical-resolution PNG data URLs:
- **Cavity Mask**: `alpha = 0` → `0 (none)`; Blue (`R < 100, B > 150`) → `1 (relief)`; Red (`R > 150, B < 100`) → `2 (through)`; Green (`G > 150, R < 100, B < 140`) → `-1 (lock_solid)`.
- **Emissive Mask**: `alpha = 0` → `0 (auto)`; Yellow/Amber (`R > 150, G > 150`) → `+1 (force emissive)`; Cyan/Blue (`B > 150, R < 100`) → `-1 (erase emissive)`.
- **Team Mask**: `alpha = 0` → `0 (auto)`; Magenta/Pink (`R > 150, B > 150`) → `+1 (force team)`; Cyan (`G > 150, B > 150, R < 100`) → `-1 (erase team)`.
