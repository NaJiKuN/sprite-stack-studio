# VoxelStack Studio Pro v2.2

A portable, zero-framework **WYSIWYG 2D Sprite-Stacking Studio, PBR Slice Baker & RTS Runtime Kit** designed for isometric / RTS assets (buildings, turrets, armor, infantry, aircraft, naval units, and props). Convert 4-view orthographic sheets (`TOP | SIDE | FRONT | BACK`) into crisp, multi-part sprite-stack atlases with Gaussian SDF normal maps, voxel AO, emissive & team-color masks, contact-footprint under-cut inpainting, GPU-safe grid atlases, and a zero-dependency ES6 runtime renderer.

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
Open `http://127.0.0.1:8765` in your browser (or open the interactive multi-building RTS runtime demo at `http://127.0.0.1:8765/runtime/runtime_demo.html`). The web studio runs in Arabic (RTL) by default with an instant **AR / EN** toggle in the top command bar.

---

## Directory Structure

```text
sprite_stack_studio/
├── server.py          # FastAPI backend, REST API, /runtime routes, LRU preview cache, batch jobs, portable ZIP
├── cli.py             # Headless single-asset and batch folder baker
├── requirements.txt   # Minimal Python dependencies (NumPy, Pillow, FastAPI, Uvicorn)
├── start.sh           # Portable Linux/macOS launcher
├── start.bat          # Portable Windows launcher
├── engine/            # Pure vectorized NumPy voxel carving, PBR baking & atlas packing
│   ├── types.py       # Shared data contracts (ViewBundle, VoxelVolume, PartRegion, BakedPart)
│   ├── presets.py     # 9 RTS category presets + faction team chips + Quick-Split part templates
│   ├── preflight.py   # 4-view extraction, border BG cleaning, elevation sky-hole clean, Auto-Align F/B, Draft scaling
│   ├── cavity.py      # Dark-faction safe local-contrast cavity suggester & relief/through carver
│   ├── carver.py      # Vectorized visual-hull & Photo-Hull carver, thin-feature protection, rounding & hollowing
│   ├── maps.py        # Gaussian SDF normals (OpenGL/DirectX), visibility-aware color, AO, emissive/team
│   ├── splitter.py    # Composite Cylinder+Box 3D part split, contact-footprint inpaint, tight XY crop
│   ├── exporter.py    # GPU-safe Auto-Grid atlas packer, VRAM estimator, sorting metadata & runtime bundler
│   ├── project.py     # Strict two-layer .ssproj v2 serializer (pipeline_preset + asset_overrides)
│   ├── batch.py       # Multi-asset batch exporter with strict per-asset override isolation
│   └── pipeline.py    # Unified end-to-end orchestration entry point
├── frontend/          # Vanilla HTML5/CSS/ES6 Bilingual Studio UI + 1:1 Pixel-Buffer Canvas2D Viewport
├── runtime/           # Zero-dependency ES6 RTS Runtime Reference Kit
│   ├── sprite_stack_runtime.js  # Low-res pixel-buffer renderer, outline post-process, re-stack & hybrid depth sorter
│   └── runtime_demo.html        # Standalone multi-building interactive RTS scene & sorting sandbox
├── uploads/           # User-uploaded sprite sheets
├── projects/          # Saved .ssproj v2 project files
└── exports/           # Exported slice bundles, batch archives, and portable studio ZIP
```

---

## Key Features

### Pro Viewport & Runtime Kit (v2.2)
- **Low-Res Offscreen Buffer + Integer Scale (`1×..6×`)**: Stacks all slices at native `1:1` pixel resolution onto an offscreen canvas (`imageSmoothingEnabled = false`) and blits to screen at exact integer zoom (`1×–6×`) for zero-mixel retro crispness, with smooth floating-point zoom available when toggled off.
- **Post-Stack Silhouette Outline (`4n` / `8n`)**: Fast pixel-exact 4-neighbor or 8-neighbor silhouette pass applied *after* stacking on the low-res offscreen buffer (with Dark, Friendly Select, Enemy Target, and Hover Amber swatches plus Studio / Desert / Concrete / Night terrain backdrops). Exported slice PNGs stay 100% pure un-outlined RGBA (`outline_baked_in_slices: false`).
- **Live `Re-stack` (`0 → 1`) + Progressive Reveal**: Scales vertical slice spacing smoothly from `0.0` (collapsed flat) to `1.0` (full height) with `easeOutCubic` Build / Demolish playback and optional Progressive Reveal (`visibleSlices` rising monotonically alongside spacing) for authentic RTS construction and demolition animations.
- **Hybrid `pos.y` / `iso_footprint` Sorting in `metadata.json`**: Every exported `metadata.json` includes a `sorting` block (`base_anchor_xy`, `footprint_xy`, `aspect_ratio`, `is_rectangular`, `recommended_sort`, `restack_default_duration_ms`, `outline_mode_recommended`, `outline_baked_in_slices`) and automatically bundles `sprite_stack_runtime.js`. Square units (`aspect_ratio < 1.25`) use fast `pos_y` sorting while rectangular buildings/ships (`aspect_ratio >= 1.25`) switch to oriented `iso_footprint` topological sorting in `sortRenderables()`.
- **Standalone RTS Runtime Demo (`/runtime/runtime_demo.html`)**: Open `/runtime/runtime_demo.html` directly from the studio (or via the Export tab button) to drag multiple live buildings and rectangular hulls across RTS terrain, test hybrid depth sorting across 360° camera yaw, toggle integer scaling and outlines, and trigger Re-stack build/demolish animations.

### Core Voxel & PBR Pipeline
- **Smart Pre-Flight & 4-View Inspector**: Automatic connected-component extraction of `[TOP, SIDE, FRONT, BACK]`, clean border background removal, elevation-only sky-hole cleaning (preserves TOP decals like helipad `'H'` markings), `SIDE` nose orientation toggle, Auto-Align F/B X-shift, and per-view integer `(dx, dy)` alignment nudges.
- **Smart Draft Mode**: Automatically previews large buildings (`W > 112px`) at `0.5×` for sub-150ms interactive updates while keeping small units (`W <= 112px`) at native `1.0×` so fine details never vanish. All painted masks and parts stay stored in canonical `1.0×` coordinates.
- **Dark-Faction Safe Cavity & Photo-Hull Carving**: Suggests recessed bays/hangars via enclosed local-frame contrast rather than raw pixel darkness, paired with `Relief Depth` carving (solid back wall `>= 2px`), silhouette-preserving Photo-Hull space carving, and `Thin-Feature Protection`.
- **Visibility-Aware Color & Gaussian SDF Normals**: First-hit camera ray visibility + dominant-face power weighting prevents asymmetric left-side features from bleeding onto the unobserved `+X` right wall when `symmetry=false`. Separable 3D Gaussian smoothing on occupancy yields smooth `OpenGL (+Y)` / `DirectX (-Y)` normal maps, AO-exempt emissive maps, and faction team-color masks.
- **Composite Multi-Part Split & Contact-Footprint Under-Cut Inpaint**: Split turrets, rotors, and radars using unions of `Cylinder` and `Box` shapes with per-part `override_rounding` and `override_hollow`, tight XY cropping, single-canonical-frame zero-wobble pivots, and multi-ring boundary diffusion inpainting strictly on true contact footprints.
- **GPU-Safe Auto-Grid Atlases & Two-Layer `.ssproj` v2**: Packs slices within `<= 4096×4096` with configurable `cell_padding` (`0 / 1 / 2 px`), empty-slice trimming, VRAM telemetry, and strict separation between reusable `pipeline_preset` and per-asset `asset_overrides` for leak-free batch exports.

---

## CLI Usage

### List Built-in Presets
```bash
python3 cli.py --list-presets
```

### Single-Asset Bake
```bash
python3 cli.py \
  --input /home/antigravity/atc_realistic_sheets/12_atc_rail_pillbox/views.png \
  --preset defense \
  --out ./exports/12_atc_rail_pillbox
```

With a saved `.ssproj` file and ZIP archive:
```bash
python3 cli.py \
  --input views.png \
  --project ./projects/12_atc_rail_pillbox.ssproj \
  --out ./exports/12_atc_rail_pillbox \
  --zip
```

### Batch Folder Bake
```bash
python3 cli.py \
  --batch-dir /home/antigravity/vid_realistic_sheets \
  --preset building \
  --out ./exports/vid_batch \
  --projects-dir ./projects \
  --zip
```

Use `--no-overrides` to ignore saved `.ssproj` per-asset overrides during a batch run.

---

## REST API & Runtime Routes Summary

| Method | Endpoint | Purpose |
| :--- | :--- | :--- |
| `GET` | `/api/health` | Runtime health, NumPy version, library count |
| `GET` | `/api/presets` | All category presets, faction team chips, and quick-split part templates |
| `GET` | `/api/library` | Built-in 48-asset sheet library + uploaded sheets |
| `GET` | `/api/asset-image` | Serves PNG image by `asset_id` or allowlisted `path` |
| `POST` | `/api/upload` | Uploads sheet to `uploads/` and runs Pre-Flight inspection |
| `POST` | `/api/inspect-views` | Extracts aligned 4 views (`top`, `side`, `front`, `back`) as base64 PNGs |
| `POST` | `/api/auto-align` | Computes optimal FRONT/BACK X-shift alignment + IoU improvement |
| `POST` | `/api/suggest-cavity` | Suggests recessed cavity overlay masks + per-view pixel counts |
| `POST` | `/api/build-preview` | Runs pipeline (`draft` or `bake`, LRU-cached) and returns slice atlases |
| `POST` | `/api/export` | Full `1.0×` production bake (`metadata.json` with `sorting` + `sprite_stack_runtime.js`) + ZIP |
| `GET` | `/api/download-export/{filename}` | Streams exported ZIP file safely from `exports/` |
| `POST` | `/api/project/save` | Saves strict two-layer v2 `.ssproj` into `projects/` |
| `GET` | `/api/project/list` | Lists saved `.ssproj` projects |
| `GET` | `/api/project/load/{asset_id}` | Loads parsed `.ssproj` JSON |
| `POST` | `/api/batch` | Starts background batch export job (faction, `ALL`, or ID list) |
| `GET` | `/api/batch/{job_id}` | Polls batch job status, progress, results, and ZIP URL |
| `GET` | `/api/download-studio-zip` | Packages and streams clean portable `sprite_stack_studio.zip` (including `runtime/`) |
| `GET` | `/runtime/{filename}` | Serves zero-dependency runtime kit (`/runtime/sprite_stack_runtime.js`, `/runtime/runtime_demo.html`) |

### Standardized 2D Mask PNG RGBA Encoding
All brush masks are exchanged as canonical-resolution PNG data URLs:
- **Cavity Mask**: `alpha = 0` → `0 (none)`; Blue (`R < 100, B > 150`) → `1 (relief)`; Red (`R > 150, B < 100`) → `2 (through)`; Green (`G > 150, R < 100, B < 140`) → `-1 (lock_solid)`.
- **Emissive Mask**: `alpha = 0` → `0 (auto)`; Yellow/Amber (`R > 150, G > 150`) → `+1 (force emissive)`; Cyan/Blue (`B > 150, R < 100`) → `-1 (erase emissive)`.
- **Team Mask**: `alpha = 0` → `0 (auto)`; Magenta/Pink (`R > 150, B > 150`) → `+1 (force team)`; Cyan (`G > 150, B > 150, R < 100`) → `-1 (erase team)`.
