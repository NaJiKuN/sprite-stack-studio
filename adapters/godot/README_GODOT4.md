# VoxelStack Studio — Godot 4.2+ / 4.3+ Reference (`v1.5.3`)

المرجع التفصيلي لمحوّل **`Path A`** (`SpriteStack2D` / `SpriteStackBatch2D`)، وحزمة **`Path B`** (`voxel_path_b/` Spatial Ortho + `10` RD Compute Shaders)، وقالب الـ RTS الحتمي **`rts_template/`** (`int64` Lockstep + `Q10-*`)، وبوابات التحقق **`G1–G22`** في محرك **Godot 4**.

> **Progressive Disclosure (الإفصاح التدريجي للعقود):**
> - **تأليف الأصول وأدوات الـ CLI (`vscsg/1`, `vscsg/2`, `build-csg`, `validate-asset`, `import-slices --watch`, `export-aseprite`, `import-vox`, `refine-ref`, `generate-map`, `validate-map`, `build-roster`):** راجع [docs/AI_MODEL_BUILDER_CONTRACT.md](../../docs/AI_MODEL_BUILDER_CONTRACT.md) و[README.md](../../README.md) بدلاً من تكرارها هنا.
> - **العقد المكثّف للوكلاء (`<= 145` سطراً):** راجع [voxel_path_b/LLM_CONTRACT.md](voxel_path_b/LLM_CONTRACT.md) قبل كتابة أي سكربت يستدعي `VoxelViewportRig` أو `VoxelWorldBatch3D`.

---

## 1. Path A — 2D Sprite-Stacking (`SpriteStack2D.gd`, `sprite_stack.gdshader`, `SpriteStackBatch2D.gd`)

محوّل تشغيل فوري لمحرك **Godot 4.2+** بدون أي إضافات خارجية: يدعم تكديس الشرائح الحقيقي، الظل الأرضي المُسقَط باتجاه الشمس (`Projected Ground Shadow`) بدون تغميق مزدوج، إضاءة `Normal-Map` الحية، التوهج (`Emissive`)، تبديل لون الفريق (`Team Color`)، قفل الباليت بالـ GPU عبر `Oklab` (`Oklab Palette Lock`)، الارتداد المستقل لكل وحدة، ونقاط الربط (`Sockets` + `Ray-AABB Occlusion`).

### 30-Second Drop-In Guide (EN)

1. Copy your exported asset folder (including `metadata.json`, slice atlases, and `godot/`) into your Godot project (e.g. `res://assets/tank/`).
2. Add a **`SpriteStack2D`** node to your 2D scene (`Add Child Node -> SpriteStack2D`) — or attach `SpriteStack2D.gd` (with `sprite_stack.gdshader`) to a `Node2D`.
3. In the Inspector, set **Manifest Path** to `res://assets/tank/metadata.json`. Live `@tool` preview renders immediately in the 2D editor.
4. **`v1.5.3` Batching & SpriteFrames:**
   - Use **`SpriteStackBatch2D.gd`** (added in `v1.5.3`) to render `100+` sprite-stacked units inside **`1` shared `SubViewport`** with `y_sort_enabled = true` and `0` leaked `RIDs`.
   - Use `SpriteStack2D.load_spritesheet_as_spriteframes(sheet_json_path)` or exported `<asset>_frames.tres` (`CanvasTexture` linking `diffuse_texture` + `normal_texture`) for zero-`.import` `AnimatedSprite2D` playback.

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

## 2. Path B — Godot 4.3+ Spatial Ortho + RD Compute SDK (`voxel_path_b/` — `v1.5.3`, `VSVX v1 + TLV`)

لمشاريع الـ RTS الثقيلة التي تتطلب **فيزياء `6-DOF` حقيقية**، و**عمق لكل بكسل (`DEPTH`)**، و**أصول `.vsvox` (`VSVX v1 + TLV` مع `ANIM` للتحريك الحجمي)**، و**خبزاً حياً على GPU عبر `10` شيدرات `RenderingDevice` Compute (`Forward+ / Mobile`)**:

> **تثبيت الحزمة داخل أي مشروع لعبة بأمر واحد:**
> ```bash
> python3 cli.py install-sdk --out ../my_rts_game/addons/voxel_path_b --clean --with-template
> ```
> ينسخ الأمر محرك الرندر والفيزياء + `LLM_CONTRACT.md` + `AI_MODEL_BUILDER_CONTRACT.md` + `STUDIO_CLI.json` + قالب `rts_template/` (مع `--with-template`).

### المكونات الأساسية داخل `voxel_path_b/`

| الملف / المجلد | الدور (`v1.5.0 – v1.5.3`) |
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
- **عقود `v1.5.3` المخططة ضمن `rts_template/`:**
  - **الإعادة واللقطات الثنائية (`VSRJ` v1 / `VSRS` v1):** سجل أوامر ولقطات مضغوطة بـ `DEFLATE` متطابقة بتّاً ببت عبر `compute_sim_lockstep_hash()`.
  - **الذكاء الاصطناعي التكتيكي (`Autopilot` / `RtsSkirmishAI`):** اقتصاد وحصاد، `build_queue` + `rally_point`، أوامر `Attack-Move / Patrol / Hold-Fire`، واحترام صارم لـ `FOW`.
  - **الصوت التركيبي (`Synth Audio`):** توليد `16-bit PCM` (`FM + Noise + Env`)، كتم العدو خلف `FOW`، وتوزيع ستيريو/توهين نسبي لمركز الكاميرا.
  - **طبقات التصحيح والخريطة المصغّرة (`F1–F6` Debug Overlays):** عرض `Flow / FOW / Blast / Nav / Perf` مع ميزانية `CombatDC <= 18` و`9/9 <= 4` عند إيقافها.

---

## 4. بوابات التحقق `G1–G22` (`Headless` + `Live Vulkan`)

تم تفكيك حزمة الاختبارات في `adapters/godot/vertical_slice/tests/` إلى وحدات `RefCounted` معيارية يقودها المنسّق `verify_vertical_slice.gd` (`gates_core_g1_g8.gd`, `gates_env_g9_g14.gd`, `gates_rts_g15_g18.gd`, `gates_v15_g19_g20.gd`, `verify_g21_rts.gd`) مع طباعة **`Structured Gate Handover Summary`** (`CombatDC <= 18`, `9/9 DC <= 4`, `0` leaked `Vulkan RIDs`, `Lockstep Hashes`, `Sim ms/tick`):

- **`G1–G21` (`v1.5.0 – v1.5.2`):** التضاريس، `ST-AN / MDF-HCR`، الشيدرات الـ `10` في `rd/`، الإطارات المكدسة `ANIM`، `Gameplay FX LUT`، `OS-HAO / OSCS / OPED`، `SHAC / CH-BPP / STAM`، التدمير الفوكسلي، `FOW`، فحص العقود في **`G12`** (`LLM_CONTRACT.md` `<= 150` سطراً في الكود / `<= 145` هدفاً، و`0` سلاسل `res://` في `voxel_path_b/*.gd`)، و**`G18-LLM`** (اختبار الوكيل المعزول للـ SDK بـ `0` تعديلات على الـ SDK)، و**`G21`** (`Q10-FIM / Q10-CBO / Q10-VSC / Q10-VFC` + `int64` Lockstep).
- **`G22` (`v1.5.3` Target Gate):** `G22-REPLAY` (`VSRJ/VSRS` bit-exact)، `G22-ECON-AI`، `G22-AUDIO`، `G22-PATH-A` (`SpriteStackBatch2D` + `SpriteFrames`)، و`G22-RTS-VK` (`Autopilot` + Minimap + `CombatDC <= 18`، `0` تسريب `RIDs`).

```bash
# فتح المشروع التفاعلي في محرر Godot 4.3+ / 4.4+:
godot --path adapters/godot

# 1) التحقق المنطقي/العقدي السريع بدون واجهة رسومية (Headless CI):
godot --headless --quit --path adapters/godot --script res://vertical_slice/tests/verify_vertical_slice.gd

# 2) التحقق البصري الحقيقي على Vulkan (يرسم الإطارات الفعلية ولوحة capture_ai_diagnostic_sheet):
xvfb-run -a -s "-screen 0 1280x720x24" env GODOT_SILENCE_ROOT_WARNING=1 \
  godot --rendering-driver vulkan --audio-driver Dummy --path adapters/godot --script res://vertical_slice/tests/verify_vertical_slice.gd
```
