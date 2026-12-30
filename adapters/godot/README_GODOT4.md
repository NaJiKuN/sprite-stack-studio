# VoxelStack Studio — Godot 4.2+ / 4.3+ Reference (`v1.6.0`)

المرجع التفصيلي لمحوّل **`Path A` + `Path A+ / Turbo`** (`SpriteStack2D` / `_fx_rid` `z_index = 1` / `terrain_occlude_z_vox` / `sprite_stack_fast.gdshader` / `SpriteStackAngleCache2D` / `SpriteStackBatch2D` `1-DC MultiMesh Swarm`)، ومنظومة التضاريس 2D الهجينة والموحّدة **`v1.5.8–v1.6.0` (`Track A` `TileSet`/`TileMapLayer` + `Track B` `VoxelTerrainCanvas2D` وجسر `vst2d/1` / `export-terrain-2d` + الإضاءة الموحّدة `u_point_lights[16]` والحجب بكسل-ببكسل/`X-Ray` والظلال الملتصقة وطبقة `fow_tex`/الجنازير/`u_tactical_rings[16]` وهرم الارتفاع ثنائي المستوى `249,418 B <= 256 KB` وقالب `template_2d/`)**، وحزمة **`Path B`** (`voxel_path_b/` Spatial Ortho + `10` RD Compute Shaders + تحسينات الدقة `PB-MATH-04..06` — مجمّدة `0 B` في `v1.6.0`)، وقالب الـ RTS الحتمي متعدد الفصائل **`rts_template/`** (`vsfactions/1` + `30` unique faction assets + `RtsAtmosphereDirector` + `RtsHeroLightPool` + `RtsMatchLobbyScene.tscn` + `5` biome maps + `int64` Lockstep `M3-01..M3-07` + `Q10-*` + `RtsMatchAssetLoader` — مجمّد `0 B` في `v1.6.0`)، وبوابات التحقق **`G1–G29`** في محرك **Godot 4**.

> **Progressive Disclosure (الإفصاح التدريجي للعقود):**
> - **تأليف الأصول وأدوات الـ CLI (`vscsg/1`, `vscsg/2`, `vsply/1`, `build-csg`, `build-ply`, `author-check`, `doc-route --schema-json`, `validate-asset`, `import-slices --watch`, `export-aseprite`, `import-vox`, `refine-ref`, `generate-map`, `validate-map`, `build-roster`, `sim-probe`):** راجع [docs/AI_MODEL_BUILDER_CONTRACT.md](../../docs/AI_MODEL_BUILDER_CONTRACT.md) و[skills/voxelstack-sprite-stacking/SKILL.md](../../skills/voxelstack-sprite-stacking/SKILL.md) و[README.md](../../README.md) بدلاً من تكرارها هنا.
> - **العقد المكثّف للوكلاء (`143 <= 145` سطراً):** راجع [voxel_path_b/LLM_CONTRACT.md](voxel_path_b/LLM_CONTRACT.md) قبل كتابة أي سكربت يستدعي `VoxelViewportRig` أو `VoxelWorldBatch3D`.

---

## 1. Path A & Path A+ / Turbo — 2D Sprite-Stacking (`SpriteStack2D.gd`, `sprite_stack.gdshader`, `sprite_stack_fast.gdshader`, `SpriteStackBatch2D.gd`, `SpriteStackAngleCache2D.gd`)

محوّل تشغيل فوري لمحرك **Godot 4.2+** بدون أي إضافات خارجية: يدعم تكديس الشرائح الحقيقي، الظل الأرضي المُسقَط باتجاه الشمس (`Projected Ground Shadow`) بدون تغميق مزدوج، إضاءة `Normal-Map` الحية، التوهج (`Emissive`)، تبديل لون الفريق (`Team Color`)، قفل الباليت بالـ GPU عبر `Oklab` (`Oklab Palette Lock`)، الارتداد المستقل لكل وحدة، ونقاط الربط (`Sockets` + `Ray-AABB Occlusion`).

### 30-Second Drop-In Guide (EN)

1. Copy your exported asset folder (including `metadata.json`, slice atlases, and `godot/`) into your Godot project (e.g. `res://assets/tank/`).
2. Add a **`SpriteStack2D`** node to your 2D scene (`Add Child Node -> SpriteStack2D`) — or attach `SpriteStack2D.gd` (with `sprite_stack.gdshader`) to a `Node2D`.
3. In the Inspector, set **Manifest Path** to `res://assets/tank/metadata.json`. Live `@tool` preview renders immediately in the 2D editor.
4. **`v1.5.3–v1.5.5` Batching, `Path A+ / Turbo` (`SingleQuadFast`, FX/Kinetics, `AngleCache`, `1-DC MultiMesh Swarm`) & SpriteFrames:**
   - Use **`SpriteStackBatch2D.gd`** to render `100–200+` sprite-stacked units inside **`1` shared `SubViewport`** with `y_sort_enabled = true`, `Camera2D` frustum culling, zoom-adaptive `z_stride`, `1 px` `texelFetch` inner separation outlines (`outline_mode = 0` safe), and `0` leaked `RIDs`.
   - Switch `SpriteStack2D.render_mode = SpriteStack2D.RenderMode.SINGLE_QUAD_FAST` (`sprite_stack_fast.gdshader`: `blend_disabled`, `12-bit RGBA32F slice_lut_tex`, `z_remap_lut`, safe `Z-Run Skip`, `1/2-Tap Self-Shadow`, dual permanent `fast_material` + `fast_shadow_material`, Dirty-Pose CPU sleep, plus `v1.5.5` **`pusher_cutout`**, front-surface Bayer **`ghost_opacity`**, **`emissive_blink_*`**, **`palette_row_*`** swaps, **`apply_velocity_tilt()`**, **`trigger_slice_build()`**, and **`attach_socket_decal()`**) — or use **`register_swarm_asset()` / `set_swarm_instances()`** for **`1-DC MultiMeshInstance2D Swarm Mode`**.
   - **`v1.5.7` Path A+ Isolated FX API (`SpriteStack2D.gd`):** `emit_dust_puff()`, `emit_muzzle_flash()`, `get_active_fx_count()`, and `clear_fx()` render into a dedicated **`_fx_rid`** (`z_index = 1`, `z_as_relative_to_parent = true`, parented strictly to `get_canvas_item()` — never `_external_outline_parent_rid`) so dust/muzzle FX never pollute `SpriteStackBatch2D._BatchOutlineViewport` alpha-IDs and auto-sleep at `0` active specks.
   - **`v1.5.8` Foreground Cliff Occlusion (`SpriteStack2D.terrain_occlude_z_vox`):** Set `terrain_occlude_z_vox` (automatically driven by `VoxelTerrainCanvas2D.sync_sprite_stack_units()`) to clip/fade lower Z-slices behind foreground 2D voxel cliffs and suppress double-drawn shadows when `terrain_occlude_z_vox > 0.5`.
   - For mobile/weak GPUs, use **`SpriteStackAngleCache2D.gd`** (lazy quantized-yaw `32/48/72` CPU `ImageTexture` LRU cache with `apply_to_sprite()`, `0` extra `SubViewports`, `0` leaked `RIDs`), or `SpriteStack2D.load_spritesheet_as_spriteframes(sheet_json_path)` / `<asset>_frames.tres` (`CanvasTexture`) for zero-`.import` `AnimatedSprite2D` playback.

### GDScript Usage Snippet (`SpriteStack2D`)

```gdscript
extends Node2D

@onready var unit: SpriteStack2D = $SpriteStack2D

func _ready() -> void:
	# 1. Load exported metadata.json (optional if manifest_path is set in Inspector)
	var err := unit.load_manifest("res://assets/tank/metadata.json")
	if err != OK:
		push_error("Failed to load sprite stack: %s" % err)
		return

	# 2. Configure team color, dynamic sun, and projected directional shadow
	unit.use_team_color = true
	unit.team_color = Color(0.18, 0.77, 0.84) # Cyan
	unit.dynamic_sun = true
	unit.sun_az_deg = 45.0
	unit.sun_elev_deg = 55.0
	unit.shadow_mode = 0 # 0 = Projected, 1 = Oval, 2 = Off

func _process(delta: float) -> void:
	unit.yaw_deg = fmod(unit.yaw_deg + 25.0 * delta, 360.0)

func fire_weapon() -> void:
	var fired: Array[Dictionary] = unit.trigger_fire("", "main")
	for hit in fired:
		if not hit["occluded"]:
			spawn_muzzle_flash(hit["position"], hit["screen_angle"])

	var exhaust := unit.get_socket_screen_pos("exhaust_l")
	if not exhaust.is_empty():
		update_smoke_emitter(exhaust["position"], exhaust["depth"], exhaust["occluded"])
```

### دليل الإعداد السريع خلال 30 ثانية (AR)

1. انسخ مجلد الأصل المُصدَّر (`metadata.json` وأطالس الشرائح و`SpriteStack2D.gd` / `sprite_stack.gdshader`) إلى مشروع Godot (مثلاً `res://assets/tank/`).
2. أضف عقدة **`SpriteStack2D`** (أو **`SpriteStackBatch2D`** في `v1.5.3` لتجميع `100+` وحدة داخل `SubViewport` واحد مع `y_sort_enabled = true`).
3. اختر `metadata.json` في حقل **Manifest Path**؛ ستظهر المعاينة ثلاثية الأبعاد فوراً داخل المحرر بفضل `@tool`.
4. **`outline_mode`**: افتراضياً `0` لأعلى أداء؛ وعند `1` (`4n`) أو `2` (`8n`) يستخدم تمريرة `SubViewport` بدقة `1:1` لتطبيق الحدود على الحواف الخارجية فقط.

---

## 1.5. Hybrid 2D Voxel-Like Terrain & Tileset Pipeline (`v1.5.8–v1.6.0` — `Track A` + Unified `Track B`)

Installed automatically into `addons/sprite_stack_2d/` by `cli.py install-sdk` (outside frozen `voxel_path_b/`).

### Track A — Voxel-Baked `TileSet` & `TileMapLayer` (`.tres` / `.tscn`)

```bash
# Bake a Wang 16 or Blob 47 voxel tileset (5 biomes, 42.8° default / 48.59° / 90°, Diffuse+Normal+Depth+AO)
python3 cli.py export-tileset --biome desert --mode wang16 --elev-deg 42.8 --maps normal,depth,ao --out ./out_tileset

# Convert a vsmap/1 JSON map directly into a stacked Godot 4.4 TileMapLayer .tscn + TileSet .tres
# (standalone SubResource .tres by default, or ExtResource when --godot-res-dir is passed)
python3 cli.py export-map-2d adapters/godot/rts_template/maps/skirmish_valley.vsmap.json \
  --mode blob47 --godot-res-dir res://assets/tiles --out ./out_map2d

# Minimal-context LLM guide for tileset / unified Track B terrain2d
python3 cli.py doc-route terrain2d
```

### Track B — Unified `VoxelTerrainCanvas2D` (`1 DC`, `249,418 B <= 256 KB` VRAM) & `vst2d/1` Scene Bridge (`v1.5.9–v1.6.0`)

![v1.6.0 Unified 2D Voxel-Like Engine Showcase](../../docs/media/v160_unified_2d_showcase.png)

`VoxelTerrainCanvas2D.gd` + `voxel_terrain_canvas2d.gdshader` render an entire `vsmap/1` heightfield on a single quad with `360°` orthographic raymarching, 1-step cliff bisection, `360°`-rotated `PointLight2D` `NORMAL` output, `Camera2D` signed `VERTEX` parity, and **`v1.6.0` unified scene integration**:
- **Unified Point Lights (`u_point_lights[16]`, `+0 DC`):** shared between `voxel_terrain_canvas2d.gdshader` and `sprite_stack_fast.gdshader` (rotated by `+part_world_yaw`, applied after `Oklab ΔL=0` & Palette Lock via `set_point_lights()` / `sync_point_lights_to_batch()`).
- **Per-Pixel Cliff Occlusion + `X-Ray` (`tag_byte = 4`):** shares `heights_wet_tex` + `terrain_cam_yaw_rad` with `SpriteStack2D` and `MultiMesh` swarms (`+0 B` VRAM); `encode_xray_alpha_tag` / `decode_xray_alpha_tag` protects `Bayer4x4` X-Ray pixels inside `_BatchOutlineSprite`.
- **Terrain-Conforming Shadows & `360°` `MultiMesh` Swarms:** top-down relative-Z march + bisection + river refraction + adaptive `5..48` sun-occlusion taps + analytical `shadow_rect` padding; `sync_batch_2d(batch, units, swarm_specs)` keeps `SpriteStack2D`, `point_lights`, `tactical` state, and `update_swarm_camera_and_sun()` `MultiMesh` swarms (`free_pool` reuse, `INSTANCE_CUSTOM`) synced across `360°`.
- **Hybrid Tactical Layer (`+0 DC`):** `fow_tex` (`129×129 FORMAT_R8`, pre-split `explored/visible` 4-tap filter), 2-bit packed **`256²` `tread_tex`** (`64×256 FORMAT_R8`, monotonic `maxi`, `stamp_tread_segment()`, cleared under craters), and terrain-wrapping vector rings **`u_tactical_rings[16]`** (`set_tactical_rings()`).
- **2-Level Conservative Height Pyramid (`P1`, `use_height_pyramid = true`):** `pyr_l1_tex` (`8×8` blocks) + `pyr_l2_tex` (`32×32` blocks, `FORMAT_RF`, `+1,088 B` -> `249,418 B <= 262,144 B` on `129×129`) with `FixAABB + Analytical 2D Grid DDA` (`MAX_MARCH_STEPS = 512`), partial BFS rebuilds on `carve_crater()`, and bit-exact parity vs linear marching.
- **Playable `2D-Native` Starter Template:** `adapters/godot/template_2d/Game2DStarterScene.tscn` with `3` pre-baked `Path A` assets (`grizzly_v2`, `trooper`, `pine_tree`, ~`64.8 KB`), installed via `python3 cli.py install-sdk --out <dir>/addons/voxel_path_b --with-2d-template [--clean]`. Preview raw terrain in `adapters/godot/vertical_slice/DemoTerrain2DScene.tscn`.
- **Live WebGL2 Track B Scene Editor (`v1.6.0`):** `frontend/modules/track_b_editor_gl.js` (`sw.js voxelstack-shell-v279`), backed by `GET /api/v2/maps/load` and `GET /api/v2/maps/props`, mirrors the 7-texture `U3+P1` pipeline in GLSL ES 3.00 with live sculpting, `20`-step `Undo/Redo`, RFC-1950 zlib, and optional `point_lights[]` / `tactical` `vst2d/1` export.

```gdscript
const _Terrain2D := preload("res://addons/sprite_stack_2d/VoxelTerrainCanvas2D.gd")

var terrain2d := _Terrain2D.new()
add_child(terrain2d)
terrain2d.load_vsmap("res://rts_template/maps/skirmish_valley.vsmap.json")

# Live crater excavation with topological river flooding
var crater: Dictionary = terrain2d.carve_crater(Vector2(16.0, -8.0), 12.0, 6.0, 1.5)

# Bi-directional world <-> canvas projection & SpriteStack2D cliff occlusion sync
var screen_pos: Vector2 = terrain2d.world_to_canvas_pos(Vector3(16.0, -8.0, 4.0))
var world_pos: Vector3 = terrain2d.canvas_to_world_pos(screen_pos)
var occ: Dictionary = terrain2d.compute_unit_occlusion(world_pos, 12.0)
var units: Array[Dictionary] = [{"node": unit_stack, "world_pos": world_pos, "unit_height_vox": 12.0}]
terrain2d.sync_sprite_stack_units(units)
terrain2d.sync_batch_2d(batch, units, swarm_specs) # v1.6.0: pushes terrain binding, u_point_lights[16], tactical & MultiMesh swarms

# v1.5.9–v1.6.0 vst2d/1 save/load state API (optional point_lights[] & tactical omitted when empty)
var state: Dictionary = terrain2d.export_scene_state_dict([{"name": "UnitAlpha", "world_xy": [16.0, -8.0], "unit_height_vox": 12.0}])
var load_res: Dictionary = terrain2d.import_scene_state_dict(state, true, "res://maps")
terrain2d.save_state_json("user://scene_state.vst2d.json")
terrain2d.load_state_json("user://scene_state.vst2d.json") # checks <= 262144 bytes before reading
```

#### Export `vsmap/1` → Runnable Godot 4.4 `Track B` Bundle (`cli.py export-terrain-2d` / `POST /api/v2/maps/export-canvas2d`)

```bash
python3 cli.py export-terrain-2d adapters/godot/rts_template/maps/skirmish_valley.vsmap.json \
  --out ./out_terrain2d [--yaw-deg 35.0] [--pitch-deg 42.8] [--pixel-scale 2.0] \
  [--state-json preset.vst2d.json] [--godot-res-dir res://maps/valley] [--no-bundle-scripts]
```

Generated portable bundle structure:
- `<map>_canvas2d.tscn` — runnable `Node2D` scene wiring `VoxelTerrainCanvas2D (z_index = -2)` + `SpriteStackBatch2D` + `PointLight2D` + `Camera2D` (loads `<map>_state.vst2d.json` via `scene_file_path.get_base_dir()`).
- `<map>.vsmap.json` — portable map copy referenced by `map_path` inside `vst2d/1`.
- `<map>_state.vst2d.json` — `vst2d/1` state JSON (`schema`, `map_path`, `biome`, `camera` with `pitch_deg ∈ [15..80]` & `pixel_scale ∈ [1.0..8.0]`, `voxel`, `lighting`, `occlusion`, `craters[] <= 64`, `units[] <= 128`, plus optional `point_lights[] <= 16` and `tactical` omitted when empty).
- `<map>_canvas2d_preview.png` — 2D preview image with crater/unit markers.
- `canvas2d_manifest.json` — summary of dimensions, biome, counts, and relative file list.
- `scripts/` (when bundled, default) — self-contained copies of `VoxelTerrainCanvas2D.gd`, `SpriteStack2D.gd`, `SpriteStackBatch2D.gd` (`class_name` stripped in bundled copies to avoid global cache collisions) plus their three `.gdshader` files.

---

## 2. Path B — Godot 4.3+ Spatial Ortho + RD Compute SDK (`voxel_path_b/` — `v1.5.9`, `VSVX v1 + TLV`, `PB-MATH-04..06`)

لمشاريع الـ RTS الثقيلة التي تتطلب **فيزياء `6-DOF` حقيقية**، و**عمق لكل بكسل (`DEPTH`)**، و**أصول `.vsvox` (`VSVX v1 + TLV` مع `ANIM` للتحريك الحجمي)**، و**خبزاً حياً على GPU عبر `10` شيدرات `RenderingDevice` Compute (`Forward+ / Mobile`)**. في **`v1.5.9`** أُجري فك تجميد انتقائي حصراً لإصلاحات الدقة **`PB-MATH-04..06`** (`VoxelWorldBatch3D.gd`: التفكيك الجبري العكسي الدقيق `quat_to_zyx_vs()` بدقة `<= 0.00005°` وتوسيع مركز `encode_cns384_k` إلى `64` بنطاق `[32..96]` = `±11.25°` عند `0.0 ULP`؛ `voxel_impostor.gdshader`: `float(cns_k - 64)`؛ `HeightMapTerrain.gd`: حافة حفرة مكافئية `4.0 * rim_u * (1.0 - rim_u)` في `stamp_crater()` بدقة `<= 0.010 vox` مقارنةً بـ `stamp_crater_q10()`). وتبقى `engine/vsvox.py` و`VoxelDebrisRig.gd` وجميع شيدرات `rd/*.glsl` الـ `10` و`LLM_CONTRACT.md` (`143 <= 145` سطراً) مجمّدة **`0 B`**.

> **تثبيت الحزمة داخل أي مشروع لعبة بأمر واحد:**
> ```bash
> python3 cli.py install-sdk --out ../my_rts_game/addons/voxel_path_b --clean --with-template
> ```
> ينسخ الأمر محرك الرندر والفيزياء + حزمة `addons/sprite_stack_2d/` (`SpriteStack2D.gd`, `SpriteStackBatch2D.gd`, `SpriteStackAngleCache2D.gd`, `VoxelTerrainCanvas2D.gd`, `sprite_stack.gdshader`, `sprite_stack_fast.gdshader`, `voxel_terrain_canvas2d.gdshader`) + `LLM_CONTRACT.md` + `AI_MODEL_BUILDER_CONTRACT.md` + `STUDIO_CLI.json` + قالب `rts_template/` (مع `--with-template`، بما في ذلك **`RtsAtmosphereDirector.gd`** و**`RtsHeroLightPool.gd`** تلقائياً عبر النسخ العودي لكل ملفات `*.gd` / `*.tscn` / `*.json`).

### المكونات الأساسية داخل `voxel_path_b/`

| الملف / المجلد | الدور (`v1.5.0 – v1.5.7`) |
| :--- | :--- |
| `LLM_CONTRACT.md` | عقد الـ LLMs المكثّف (`143` سطراً <= `145`: `HARD INVARIANTS`، جداول `Schema`، `[rendering]`، ومثال مشهد عامل). |
| `VoxelViewportRig.gd` | عقدة الغلاف (`Control`): تدير Dual `SubViewport` بلا تأخر إطار (`EntityID` خطي HDR + `ArtPixel` مثبّت `Texel-Snapped` + `Sharp-Bilinear AA`)، `VoxelOutlineCompositor`، `VoxelPostFXCompositor`، `compute_lockstep_hash()`، `capture_ai_diagnostic_sheet()`، `capture_filmstrip_png()`، `get_gpu_frame_timings()`، و`run_scene_audit()`. |
| `VoxelWorldBatch3D.gd` | منسّق المشهد الهجين (`20 floats/instance`، ترميز `15-bit` OBB `micro_code` في `INSTANCE_CUSTOM.w`، مجمّع فتحات **`10-bit` `fp16`-safe (`1..1021`؛ `1022/1023` للمخططات) + بت تحديد `bit 10`** + `13-bit` depth guard)، `1024×2 RGBA8` Gameplay FX LUT، دعم `clip / clip_time / frame_idx`، `IHES` (`16`-facing elastic bending)، و`reload_vsvox_asset()`. |
| `VsvoxLoader.gd` | قراءة `.vsvox` (`VSVX v1 + TLV`) عبر `C++ zlib`، فحص `CHUNK_CRITICAL / ADVISORY`، وبناء `ImageTexture3D (W×D×(Z*F))` مع `SkinTable` و`frame_bounds` و`clips` و`socket_deltas` و`attach_deltas`. |
| `VoxelAtlasLRU.gd` + `VoxelHandbackController.gd` | مدير `2048² Bucketed Slabs LRU` (`32..256 px` مع إعادة تدوير ذرّية للـ `Super-Blocks`) + آلة حالات `IMPOSTOR ↔ RAY_MARCH ↔ HANDBACK_SLEW` واستثناء `OPRT-8` (`±8°` في `1 DC`). |
| `VoxelRDComputeBaker.gd` + `rd/*.glsl` (**`10`** شيدرات GLSL 450) | **`10` شيدرات RD Compute:** `voxel_bake_impostor.glsl`, `voxel_bake_shadow.glsl`, `voxel_shadow_compose.glsl`, `voxel_env_surf.glsl`, `voxel_env_wave.glsl`, `voxel_particles_sim.glsl`, `voxel_outline_comp.glsl`, `voxel_brick_carve.glsl`, `voxel_bloom_down.glsl`, `voxel_postfx_comp.glsl` مع تنظيف `FIFO` آمن (`0` تسريب `RIDs`). |
| `VoxelOutlineCompositor.gd` + `VoxelPostFXCompositor.gd` | `VoxelOutlineCompositor` (`10-bit EntityID` + `13-bit` depth guard) + ترقيات `v1.5.0` في `VoxelPostFXCompositor` (`POST_OPAQUE` `OS-HAO` + `OSCS` + `OPED` + Valley Mist + odd-exact `textureGather` Bilateral Bloom). |
| `VoxelDestructibleVolume.gd` + `VoxelFogOfWar.gd` + `VoxelVfxDirector.gd` | تدمير فوكسل `Copy-on-First-Carve` (`RGBA8` + `Brick-Graph BFS` عبر `voxel_brick_carve.glsl`)، ضباب حرب `128×128 RG8` 3D Shadowcasting (`VoxelFogOfWar`)، ومؤثرات `MultiMesh` أحادية الشادر (`<= 2` DCs). |
| `VoxelEnvironmentModule.gd` + `VoxelDebrisRig.gd` | بيئة `rig.enable_environment()`: `8/9` انعكاسات ماء + Caustics، آثار `1024²`، أمواج `512²`، عشب `8×8`، `2,048` جسيم `19-bit`، وحطام `6-DOF` حتمي (`1/60 s` Lockstep + `wreck_mask`) ينام عند زوم `9/9`. |
| `voxel_strategic_icon.gdshader` + `HeightMapTerrain.gd` + `ChassisSpringODE.gd` | ذوبان زوم `9/9` (`<= 4` DCs)، تضاريس `RG32F` + `4:1` Concentric Clipmap (`vsmap/1` `Q22.10`) + `256² R16F` 2D-DDA Hero PointLights + `SHAC`/`CH-BPP`/`STAM`، وتعليق `ChassisSpringODE` الحتمي (`20/60/144 Hz`). |

---

## 3. قالب الـ RTS الحتمي (`rts_template/` — `int64` Lockstep + `Q10-*`)

يوفر `adapters/godot/rts_template/` بداية جاهزة لألعاب RTS حتمية بالكامل برياضيات **`int64` Fixed-Point (`Q22.10`)**:

- **الملفات الأساسية (`v1.5.2`):**
  - `RtsStarterScene.tscn` + `maps/skirmish_valley.vsmap.json`: مشهد الإقلاع وخريطة `vsmap/1` متعددة المناطق الحيوية والجسور.
  - `RtsGameRoot.gd`: ربط المحاكاة الحتمية بـ `VoxelViewportRig`، الكاميرا، الإدخال، الفوهات، الالتقاط الدقيق، وتنظيف `idempotent` في `_exit_tree()`.
  - `RtsUnitSim.gd`: محاكاة الوحدات، القتال، البناء، والحصاد مع **`Q10-VFC`** (`O(U)` Intrusive Spatial Hash + Predictive TTC + Bridge Zipper-Merge).
  - `RtsFlowField.gd`: ملاحـة وتفاعـل بيئـي حتمـي يشمل **`Q10-HBF` / `SP-RFF + Q10-FIM`** (Upwind Eikonal `16×16` sectors)، **`Q10-CBO`** (تمدد الانفجار المحصور والضغط `<= 149`)، **`Q10-VSC`** (التمويه بالظل الحجمي في مسيرة شمسية واحدة)، و**`Q10-ACL`** (مسارات التدفق العكسي متباينة الاتجاه).
  - `RtsHud.gd`: واجهة اختيار الوحدات، الموارد، وأوامر البناء.
- **قدرات `v1.5.3` المنفّذة ضمن `rts_template/`:**
  - **الإعادة واللقطات الثنائية (`VSRJ` v1 / `VSRS` v1–v2):** سجل أوامر ولقطات مضغوطة بـ `DEFLATE` متطابقة بتّاً ببت عبر `compute_sim_lockstep_hash()` (`F5`/`F9`).
  - **الذكاء الاصطناعي التكتيكي (`RtsSkirmishAI.gd`):** اقتصاد وحصاد، `build_queue` + `rally_point`، أوامر `Attack-Move / Patrol / Stop / Hold-Fire`، واحترام صارم لـ `FOW` (`F8` Autopilot).
  - **الصوت التركيبي (`RtsAudioBus.gd`):** توليد `16-bit 22050 Hz PCM` في الذاكرة (`FM + Noise + Env`)، كتم العدو خلف `FOW`، وتوزيع ستيريو/توهين نسبي لمركز الكاميرا (`fire`, `laser`, `blast`, `hit`, `build`, `ui`, `artillery`, `missile`, `ability`).
  - **طبقات التصحيح والخريطة المصغّرة (`RtsDebugOverlay.gd`, `RtsHud.gd`):** عرض `F1–F6` (`Flow / FOW / Blast / VSC / ACL / Perf`) مع `+0` DCs عند إيقافها، وخريطة مصغّرة قابلة للنقر.
- **منظومة الفصائل المتعددة والمقذوفات والبث (`v1.5.4`):**
  - **3 فصائل غير متماثلة (`data/factions_v1.json` + `RtsFactionDB.gd`):** فصائل `vanguard`, `synapse`, `nomad` (مع بقاء `"legacy_skirmish"` افتراضياً لحماية `G16` الذهبية)، ودعم `num_factions ∈ {2, 3}`، وشبكة الطاقة والتقنية (`low_power` وإشارات `prereq_tags`).
  - **المقذوفات الحتمية `int64` والأبراج والقدرات:** `WEAPON_ARTILLERY` (قوس نسبي، استبعاد المنطقة الميتة، تصادم مرحلي على `hit_layer=0` ومنع حفر قاع النهر أسفل الجسور)، `WEAPON_AA_HOMING` (`isqrt_i64`)، الأبراج الدوّارة (`48` زاوية، فصل بتّات `static_obs_u8` `0x01`/`0x02`)، القدرات الأربع `CMD_USE_ABILITY=14` (`Q`)، ورؤية رادار حتى `26` خلية بلا إعماء ذاتي (`self_skip_cells`).
  - **بث الأساطيل الكبيرة وإعادة بناء المنصة (`RtsMatchAssetLoader.gd`, `RtsHud.rebind_rig()`, `RtsGameRoot.rebuild_match_rig()`):** تحميل `shared + Tier 1` فقط عند البدء (`0 B` للفصيل غير المشارك)، بث استباقي `<= 2/frame` للترقيات، وحارس `ensure_asset_registered_now()` في المواضع الخمسة قبل الرندر والنحت والحطام والمقابس والمعاينة.

- **توسعات `v1.5.6` ضمن `rts_template/` (الأصول الفريدة، الردهة، والخرائط الـ 5):**
  - **30 أصلاً فريداً للفصائل الـ 3 (`factions_v1.json`):** `10` أصول مميزة لكل فصيل (`vanguard`, `synapse`, `nomad` — `18 vsply/1` + `12 vscsg/2`، `0` عناصر بديلة مشتركة)، مع الحفاظ على `6` `part_rigs` و`2` `clip_tables` إرثية، ودعم **`no_shadow_parts`** لتجنب ظلال الأجزاء الشفافة أو المؤثرات، وضبط ميزانية `3-FFA` المتأخرة عند **`14/64 SB` Impostor** و**`12/16 SB` Shadow** (`<= 13/16`).
  - **ردهة المباريات ومتصفح الإعادات (`RtsMatchLobby` + `RtsMatchLobbyScene.tscn`):** اختصار **`Lobby (L)`** يفتح واجهة اختيار الفصائل/الخريطة وتبويب `Replays & Snapshots`؛ حفظ/استعادة حزم القرص **`.vsrs` + `.vsrj` + `.meta.json`** (`initial_rng_seed`, `match_cfg`, `spawn_indices`) عبر `save_replay_bundle_to_disk()` / `load_saved_snapshot()` / `play_saved_replay()`. (`RtsStarterScene.tscn` يبدأ بـ `show_lobby_on_start == false` بينما `RtsMatchLobbyScene.tscn` يبدأ بـ `true`.)
  - **5 خرائط بيومية متماثلة (`rts_template/maps/*.vsmap.json`):** `skirmish_valley`, `desert_canyon`, `arctic_ridge`, `archipelago_straits`, و`urban_ruins` بنقاط نشر قطرية **`[0, 2]`** لمواجهات `1v1` وموارد جافة قابلة للملاحة.

- **توسعات `v1.5.7` ضمن `rts_template/` (الطقس، الغبار المقترن بالتربة، الإضاءة البطولية، والكينماتيكا الثانوية):**
  - **`RtsAtmosphereDirector.gd`:** يضبط العشب والرياح و**`#4B Valley Mist`** حسب الـ `biome` (`clear`, `sandstorm`, `snowfall`, `ash_rain` عبر `set_weather(mode)`، مع تعطيل الضباب تلقائياً في `legacy_skirmish`)، وينفّذ `sample_soil_dust_profile()` (إخماد الغبار على الطرق `splat B > 90`، رذاذ مائي، وغبار جاف)، ويدخل في سبات تلقائي عند زوم `9/9` (`icon_melt_u >= 0.5`).
  - **`RtsHeroLightPool.gd`:** مجمّع إضاءة قتالية ذو أولوية **`8/32`** (`MAX_HERO_SHADOW_LIGHTS = 8` مع تخفيض سلس داخل `MAX_TOTAL_LIGHTS = 32`)، مظروف **`ADSR`** تربيعي غير خطي مع وميض `sustain`، تقليم نصف القطر عبر `8` أشعة `FOW`، وسبات تلقائي عند `icon_melt_u >= 0.5`.
  - **`RtsGameRoot.gd` (`set_weather()`, `get_v157_fx_telemetry()`):** يوفّر قياسات Render-only غير مؤثرة على الـ Lockstep (`wake_emitters_pushed`, `tread_emitters_pushed`, `soil_dust_spawned`, `asset_debris_spawned`, `fow_blocked_fx`, `max_visual_tilt_deg`, ومعلومات `atmosphere`/`lights`)، ويفرض كينماتيكا ثانوية دائرية محصورة ضمن **`OPRT-8 <= 7.5°`** (`parts_raymarch == 0`).

- **تحصين نواة المحاكاة في `v1.5.9` (`M3-01..M3-07`, `Lockstep Hash = 3592460399058673855`):**
  - `RtsFlowField.gd`: تلاشي أخطار الجسور في الطبقة `L1` (`M3-01`)، طيّ أعلى `32` بتّاً في `fnv1a_step()` (`M3-04`)، ومقاربة كسرية `Q12` لـ `atan2_bam()` بخطأ أقصى `<= 0.647 BAM` (`M3-07`).
  - `RtsUnitSim.gd` + `RtsGameRoot.gd:1306`: قصّ شعاعي دائري `ceil isqrt` لـ `OPRT-8 <= 7.734°` مع قسمة بترية تمنع التصاق `-1 BAM` وبناء Pure-Swing `q_tilt` خالٍ من انجراف `yaw` (`M3-02`, `M3-06`)، مزيج `Q10` غير مُزاح وكشف الانعكاس `180°` لـ `WEAPON_AA_HOMING` لجميع قيم `blend` (`M3-03`)، وطيّ طول/محتوى `build_queue` ببادئة طول (`M3-05`).
  - خط الأساس الرسمي الجديد لبصمة **`v1.5.9 Lockstep Hash = 3592460399058673855`** (متطابق بتّاً ببت عبر `20/60/144 Hz + Repeat + VSRS + Replay`).

---

## 4. بوابات التحقق `G1–G29` (`Headless` + `Live Vulkan`) ومسبار التوازن `sim-probe`

تم تفكيك حزمة الاختبارات في `adapters/godot/vertical_slice/tests/` إلى `14` وحدة `RefCounted` معيارية يقودها المنسّق `verify_vertical_slice.gd` (`gates_core_g1_g8.gd`, `gates_env_g9_g14.gd`, `gates_rts_g15_g18.gd`, `gates_v15_g19_g20.gd`, `verify_g21_rts.gd`, `verify_g22_v153.gd`, `verify_g23_factions.gd`, `verify_g23_path_a.gd`, `verify_g24_path_a_plus.gd`, `verify_g25_v156.gd`, `verify_g26_v157.gd`, `verify_g27_v158.gd`, `verify_g28_v159.gd`, `verify_g29_v160.gd`) مع دعم الفلترة السريعة `-- --gate=G29` وطباعة **`Structured Gate Handover Summary`** (`CombatDC <= 18`, `9/9 DC <= 4`, `0` leaked `Vulkan RIDs`, `Lockstep Hashes`, `Sim ms/tick`):

- **`G1–G22` (`v1.5.0 – v1.5.3`):** التضاريس، `ST-AN / MDF-HCR`، الشيدرات الـ `10` في `rd/`، الإطارات المكدسة `ANIM`، `Gameplay FX LUT`، `OS-HAO / OSCS / OPED`، `SHAC / CH-BPP / STAM`، التدمير الفوكسلي، `FOW`، فحص العقود (`LLM_CONTRACT.md = 143` و`0` مسارات `res://` في `voxel_path_b/*.gd`)، `G18-LLM`، `G21` (`Q10-*`)، و`G22` (`VSRJ/VSRS`, `AI`, `Audio`, `Path A 100u`).
- **`G23` (`v1.5.4`):** `G23-CPU-TECH-POWER` (`3` فصائل، طاقة، رؤية `26c/23c`، `Slot 2` عند `(-288,-288)`، صفر حرق رصيد)، `G23-CPU-BALLISTICS-ABILITIES` (مدفعية + `AA_HOMING` + قدرات + بتّات `0x01/0x02`)، `G23-CPU-LOCKSTEP-VSRS` (`20/60/144 Hz` + `VSRS v1/v2`)، `G23-VK-STREAMING` (`RtsMatchAssetLoader` + `rebuild_match_rig()` + `F9` lazy carve + `CombatDC <= 18` + `SB` فعلي)، و`G23-PATH-A-PERF` (`200u SingleQuadFast` + `1-DC MultiMesh Swarm` + `z_remap_lut` + نوم CPU + `0` تسريب).
- **`G24` (`v1.5.5`):** `G24-PATH-A-PLUS` (`Headless + Live Vulkan`) يتحقق من `ghost_opacity`، `pusher_cutout`، `emissive_blink_*`، `palette_row_*`، `apply_velocity_tilt()`، `trigger_slice_build()` (مع العودة لسبات المعالج)، `attach_socket_decal()`، حزمة `Scale2x` 2×، وكاش الزوايا `SpriteStackAngleCache2D` (`steps=48`, LRU eviction, `apply_to_sprite()`, `0` تسريب `orphans=0`).
- **`G25-v156` (`v1.5.6`, aliases `G25` / `G25-V156` / `G25-V160`):** `G25-CPU-UNIQUE-ROSTER` (فك ترميز جميع الـ `30` أصلاً فريداً والتحقق من `part_rigs`/`no_shadow_parts`/`clip_tables` وبقاء الأصول الإرثية)، `G25-CPU-LOBBY-REPLAY` (`RtsStarterScene` مقابل `RtsMatchLobbyScene`، حفظ/استعادة `.vsrs/.vsrj/.meta.json` على `desert_canyon` ثم التبديل إلى `1v1 arctic_ridge` `[0,2]` ومطابقة `lockstep_hash`)، و`G25-VK-UNIQUE-3FFA` (`CombatDC=6<=18`, `9/9 StratDC=3<=4`, `ShdSB=4/16<=13`, `ImpSB=4/64`, تمييز لوني ثلاثي الفصائل، `0` تسريب `RIDs`).
- **`G26-v157` (`v1.5.7`, aliases `G26` / `G26-V157` / `G26-ATMOSPHERE`):** `G26-CPU-RIGS` (`type 0/1/2` و`half_track_w + 3.0`), `G26-CPU-ATMO` (العشب على الخرائط الـ `5`، `#4B Valley Mist`، إخماد الطرق `splat B > 90`، `snowfall/ash_rain`، سبات `9/9`), `G26-CPU-HERO-LIGHTS` (`8/32` أولوية، `ADSR`، تقليم `FOW`)، `G26-CPU-LOCKSTEP-FOW` (إطلاق/منع `wake`/`tread`/`debris` تحت `FOW`، `OPRT-8 <= 7.5°` و`parts_raymarch == 0`، تطابق `20/60/144 Hz` على `desert_canyon`)، `G26-CPU-PATHA-FX` (عزل `_fx_rid` في `SpriteStack2D`)، وLive Vulkan (`CombatDC <= 18`, `9/9 StratDC <= 4`, `Shadow SB <= 13/16`, `0` تسريب `RIDs`).
- **`G27-v158` (`v1.5.8`, alias `G27`):** يتحقق من `VoxelTerrainCanvas2D` (`1 DC`, `0` children, `<= 256 KB` VRAM، `360°` ortho raymarch + 1-step cliff bisection + `360°` `PointLight2D` `NORMAL`, `Camera2D` signed `VERTEX` parity, `carve_crater()` + topological river flooding)، `SpriteStack2D.terrain_occlude_z_vox` cliff occlusion، `DemoTerrain2DScene.tscn`، وتكامل حزمة Track A (`TileSet` / `TileMapLayer`) بدون أي تسريب `RIDs`.
- **`G28-v159` (`v1.5.9`, aliases `G28` / `G28-V159`):** يتحقق من جميع العلل الـ `10` بعد الإصلاح (`M3-01..M3-07` و`PB-MATH-04..06`) بأمثلتها المضادة المباشرة، وثبات **`v1.5.9 Lockstep Hash = 3592460399058673855`** عبر `20/60/144 Hz`، ودورة حفظ/استعادة `vst2d/1` (بما في ذلك إعادة بناء `_height_wet_buf` ورفض المدخلات الفاسدة)، وتصدير وتحميل حزمة `<map>_canvas2d.tscn` عبر `cli.py export-terrain-2d` في Live Vulkan (`1 DC`, `0` children, `<= 256 KB` VRAM، `orphans_delta == 0`، `0` تسريب `RIDs`).
- **`G29-v160` (`v1.6.0`, aliases `G29` / `G29-V160` / `G29-UNIFIED-2D`):** يتحقق من الإضاءة النقطية الموحّدة `u_point_lights[16]` (`+0 DC`)، الحجب بكسل-ببكسل مع `X-Ray` نظيف (`tag_byte = 4`)، الظلال الملتصقة بالتضاريس (`5..48` sun taps + انكسار الماء + منع الرسم فوق الجروف الأمامية)، دوران حشود `MultiMesh` بزاوية `360°` عبر `sync_batch_2d()`، عزل `fow_tex` + آثار الجنازير `2-bit 256²` `tread_tex` + حلقات `u_tactical_rings[16]`، هرم الارتفاع ثنائي المستوى (`249,418 B <= 256 KB`، مطابقة بتّية أمام المسير الخطي)، وتشغيل قالب `template_2d/Game2DStarterScene.tscn` مع لقطة العرض `docs/media/v160_unified_2d_showcase.png` (`Leaked RIDs == 0`, `orphans_delta == 0`).

```bash
# فتح المشروع التفاعلي في محرر Godot 4.3+ / 4.4+:
godot --path adapters/godot

# 1) التحقق المنطقي/العقدي السريع بدون واجهة رسومية (كامل G1–G29 أو بوابة محددة):
godot --headless --quit --path adapters/godot --script res://vertical_slice/tests/verify_vertical_slice.gd
godot --headless --quit --path adapters/godot --script res://vertical_slice/tests/verify_vertical_slice.gd -- --gate=G29

# 2) التحقق البصري الحقيقي على Vulkan (G1–G29 كامل أو -- --gate=G29):
xvfb-run -a -s "-screen 0 1280x720x24" env GODOT_SILENCE_ROOT_WARNING=1 \
  godot --rendering-driver vulkan --audio-driver Dummy --path adapters/godot --script res://vertical_slice/tests/verify_vertical_slice.gd -- --gate=G29

# 3) مسبار التوازن الحتمي للـ RTS:
python3 cli.py sim-probe --factions vanguard,synapse,nomad --ticks 120 --seed 1337 --json
```
