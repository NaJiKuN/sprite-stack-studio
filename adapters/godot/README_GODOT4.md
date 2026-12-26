# VoxelStack Studio — Godot 4.2+ Export Adapter (`SpriteStack2D`)

محوّل تشغيل فوري لمحرك **Godot 4.2+** بدون أي إضافات خارجية: يدعم تكديس الشرائح الحقيقي، الظل الأرضي المُسقَط باتجاه الشمس (`Projected Ground Shadow`) بدون تغميق مزدوج، إضاءة `Normal-Map` الحية، التوهج (`Emissive`)، تبديل لون الفريق (`Team Color`)، قفل الباليت بالـ GPU عبر `Oklab` (`Oklab Palette Lock`)، الارتداد المستقل لكل وحدة، ونقاط الربط (`Sockets` + `Ray-AABB Occlusion`).

---

## 30-Second Drop-In Guide (EN)

1. Copy your exported asset folder (including `metadata.json`, slice atlases, and `godot/`) into your Godot project (e.g. `res://assets/tank/`).
2. Add a **`SpriteStack2D`** node to your 2D scene (`Add Child Node -> SpriteStack2D`) — or attach `godot/SpriteStack2D.gd` to a `Node2D`.
3. In the Inspector, set **Manifest Path** to `res://assets/tank/metadata.json`. Live `@tool` preview renders immediately in the 2D editor!

### GDScript Usage Snippet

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
	# Rotate the unit or aim its turret smoothly
	unit.yaw_deg = fmod(unit.yaw_deg + 25.0 * delta, 360.0)

func fire_weapon() -> void:
	# 3. Fire muzzles (alternating/simultaneous) + trigger per-node recoil
	var fired: Array[Dictionary] = unit.trigger_fire("", "main")
	for hit in fired:
		if not hit["occluded"]:
			spawn_muzzle_flash(hit["position"], hit["screen_angle"])

	# 4. Query any socket directly (exhaust, radar light, muzzle)
	var exhaust := unit.get_socket_screen_pos("exhaust_l")
	if not exhaust.is_empty():
		update_smoke_emitter(exhaust["position"], exhaust["depth"], exhaust["occluded"])
```

---

## دليل الإعداد السريع خلال 30 ثانية (AR)

1. انسخ مجلد الأصل المُصدَّر (الذي يحتوي على `metadata.json` وأطالس الشرائح ومجلد `godot/`) إلى داخل مشروع Godot (مثلاً `res://assets/tank/`).
2. أضف عقدة **`SpriteStack2D`** إلى مشهدك ثنائي الأبعاد (أو اربط السكربت `godot/SpriteStack2D.gd` بعقدة `Node2D`).
3. من لوحة الخصائص (**Inspector**)، اختر ملف `metadata.json` في حقل **Manifest Path**؛ ستظهر المعاينة ثلاثية الأبعاد فوراً داخل المحرر بفضل `@tool`!

### التحكم البرمجي (الارتداد، الفوهات، الشمس، ولون الفريق)

- **`load_manifest(path)`**: تحميل ملف `metadata.json` وجميع خرائط `Color / Normal / Emissive / Team Mask` مع بناء جدول `palette_oklab` على الـ GPU.
- **`trigger_fire(part_id, fire_group)`**: إطلاق النار مع تبديل الفوهات تلقائياً وتطبيق ارتداد مستقل لكل نسخة `SpriteStack2D` على الخريطة.
- **`get_socket_screen_pos(socket_id)`**: إرجاع موقع الشاشة (`position`)، زاوية الاتجاه ثلاثي الأبعاد (`screen_angle`)، العمق (`depth`)، وحالة الحجب الهندسي (`occluded` عبر اختبار `Ray-AABB`).
- **الظل المُسقَط ولون الفريق والشمس**: اضبط `shadow_mode` (`0 = مُسقَط باتجاه الشمس`، `1 = بيضاوي`، `2 = إيقاف`) و`use_team_color` / `team_color` و`sun_az_deg` / `sun_elev_deg` مباشرة من الـ Inspector أو الكود.
- **حدود السيليويت (`outline_mode`)**: افتراضياً `0` (إيقاف) لأعلى أداء؛ عند ضبطه على `1` (`4n`) أو `2` (`8n`) يستخدم `SpriteStack2D` تمريرة `SubViewport` داخلية بدقة `1:1` لتطبيق شادر الحدود على الحواف الخارجية فقط دون خطوط بين الشرائح.

---

## Path B — Godot 4.3+ Spatial Ortho + RD Compute Drop-In SDK (`voxel_path_b/` — `v1.4.0`, `VSVX v1 + TLV ANIM`)

لمشاريع الـ RTS الثقيلة أو التي تتطلب **فيزياء 6-DOF حقيقية (منحدرات، تعليق، رفع سبطانات)**، و**عمق لكل بكسل (`DEPTH`) بلا أخطاء فرز**، و**رسوميات فوكسل حجمية مكدَّسة بالعمق (`VSVX v1 + TLV ANIM`)**، و**بيئة معركة حية (`8/9` انعكاسات ماء، أمواج، عشب، جسيمات، وحطام `6-DOF`)**، و**خبز حي على الـ GPU عبر `RenderingDevice` Compute Shaders (`Forward+ / Mobile`)**:

> **تثبيت الحزمة داخل أي مشروع لعبة بأمر واحد:**
> ```bash
> python3 cli.py install-sdk --out ../my_rts_game/addons/voxel_path_b --clean
> ```
> ينسخ الأمر تلقائياً محرك الرندر والفيزياء + **`LLM_CONTRACT.md`** + **`AI_MODEL_BUILDER_CONTRACT.md`** + **`STUDIO_CLI.json`** (مسار `cli.py` لبناء أصول `.vsvox` جديدة مباشرةً من مستودع اللعبة).

| الملف داخل `voxel_path_b/` | الدور (`v1.4.0`) |
| :--- | :--- |
| `LLM_CONTRACT.md` | عقد الـ LLMs المكثّف (`<= 150` سطراً: `HARD INVARIANTS`، جداول `Schema`، بلوك `[rendering]`، مثال مشهد عامل، وأوامر التحقق `--headless` و`Vulkan` البصري). |
| `AI_MODEL_BUILDER_CONTRACT.md` + `STUDIO_CLI.json` | عقد تأليف المجسمات (`vscsg/1 + clips`, `import-slices --watch`, `import-vox`, `refine-ref`) ومسار `cli.py` المحفوظ تلقائياً عبر `install-sdk`. |
| `VoxelViewportRig.gd` | **عقدة الغلاف الشاملة (`Control`)**: تدير Dual `SubViewport` بلا تأخر إطار (`EntityID` خطي HDR أولاً + `ArtPixel` مثبّت على مستوي الأرض `Texel-Snapped` + `Sharp-Bilinear AA`)، `VoxelOutlineCompositor`، `attach_terrain()`، `add_world_node()`، `enable_environment()`، `screen_to_ground_vs()`، `pick_entity_at_screen()`، **`compute_lockstep_hash()`** (`64-bit` FNV-1a)، **`capture_ai_diagnostic_sheet()`** (`2×2` QA PNG)، **`get_gpu_frame_timings()`** (5 تمريرات Vulkan)، و`run_scene_audit()`. |
| `VoxelWorldBatch3D.gd` | منسّق المشهد الهجين (`20 floats/instance`، `18-bit` `MODEL_MATRIX[2]` مع `9-bit rel_yaw_384`)، ومجمّع فتحات **`EntityID` كسول `10-bit` آمن لـ `fp16` (`1..1,023` وحدة مرئية + بت تحديد `bit 10`)**، ودعم `clip / clip_time / frame_idx` و`Hip Bobbing` و`contact_ao` و`damage_level` و`prewarm_clip()` و`reload_vsvox_asset()` وتحذيرات `_warn_once()` (`asset_id`, `id`, `part_poses`, `recoil_by_part`, `only_part_id`, `hidden_parts`, `clip`, `sockets`). |
| `VsvoxLoader.gd` | قراءة `.vsvox` (`VSVX v1 + TLV`) عبر `C++ zlib` (`< 4 ms` لـ `trooper`/`mech_walker`، `< 6 ms` لـ `power_factory_128`)، فحص `CHUNK_CRITICAL / ADVISORY`، وبناء `ImageTexture3D (W×D×(Z*F))` مكدَّس مع `SkinTable` و`frame_bounds` و`clips` و`socket_deltas` و`attach_deltas`. |
| `VoxelAtlasLRU.gd` + `VoxelHandbackController.gd` | مدير `2048² Bucketed Slabs LRU` (`32 / 64 / 96 / 128 / 192 / 256 px` + **إعادة تدوير ذرّية للـ `Super-Blocks`** + أولوية `2 FIFO + 6 Top-Fanout`) + آلة حالات `IMPOSTOR ↔ RAY_MARCH ↔ HANDBACK_SLEW` بـ Hysteresis واستثناء `Pure-Yaw` والقفز الفوري `budget_defer_only`. |
| `VoxelRDComputeBaker.gd` + `rd/*.glsl` | `7` شيدرات GLSL 450 Compute (`Impostor`, `Shadow`, **`16×16` Shared-Memory Tile-Binned Shadow + Night-Safe/Hill-Locked Contact AO**, `EnvSurf`, `EnvWave`, `Particles`, `Outline`) مع تنظيف `FIFO` آمن على خيط الرندر (`0` تسريب `RIDs`). |
| `VoxelEnvironmentModule.gd` + `VoxelDebrisRig.gd` | بيئة المعركة الحية الاختيارية بسطر واحد (`rig.enable_environment()`): **`8/9` انعكاسات ماء متحركة (`det=+1`)**، `1024² @ 1:1` آثار جنازير وحفر، `512²` أمواج `Velocity-Verlet`، عشب عنقودي `8×8` (`1 DC`)، `2,048` جسيم فوكسل `19-bit` (`1 DC`)، وحطام أبراج `6-DOF` حتمي (`1/60 s` Lockstep + غطاء تكتيكي `wreck_mask`) مع نوم تلقائي عند زوم `9/9`. |
| `VoxelOutlineCompositor.gd` + `voxel_entity_id.gdshader` | `CompositorEffect` لحدود `10-bit EntityID` الموجَّهة بالعمق (`1..1,023` وحدة، `Z=0` كامل، صفر خطوط داخلية، صفر خطوط شبحية لـ OBB على إطارات الانبطاح، وفصل نظيف داخل الأسراب المحدّدة). |
| `voxel_strategic_icon.gdshader` | تمريرة `9/9 Strategic Zoom Icon Melt` الإجرائية (`0.32 s` مع Hysteresis `0.42/0.48`): تُذيب `150–462+` وحدة في **`1` Instanced Draw Call** (`<= 4` إجمالي). |
| `HeightMapTerrain.gd` + `terrain_pixel.gdshader` + `ChassisSpringODE.gd` | تضاريس `RG32F` مزاحة على GPU (`stamp_crater < 0.25 ms` بلا `rebuild_mesh` + `is_flooded` / `get_passability_info`) + إضاءة `Oklab ΔL=0` و`32` PointLights + فيزياء تعليق مغلقة (`20/60/144 Hz` حتمي، `Squat & Dive`، ومثبّت برج `80%`). |

### تشغيل المشهد التفاعلي واختبارات `G1–G14` (Headless + Live Vulkan البصري)

```bash
# فتح المشروع التفاعلي مباشرة في محرر Godot 4.3+ / 4.4+:
godot --path adapters/godot

# 1) التحقق المنطقي/العقدي السريع بدون واجهة رسومية (CI / Headless — لا يرسم صوراً):
godot --headless --quit --path adapters/godot --script res://vertical_slice/tests/verify_vertical_slice.gd

# 2) التحقق البصري الحقيقي على Vulkan (يرسم الإطارات الفعلية ولوحة capture_ai_diagnostic_sheet حتى بلا شاشة أو GPU!):
xvfb-run -a -s "-screen 0 1280x720x24" env GODOT_SILENCE_ROOT_WARNING=1 \
  godot --rendering-driver vulkan --audio-driver Dummy --path adapters/godot --script res://vertical_slice/tests/verify_vertical_slice.gd
```

### مثال استخدام سريع لـ Path B عبر `VoxelViewportRig` (GDScript `v1.4.0`)

```gdscript
extends Control

const _Rig := preload("res://addons/voxel_path_b/VoxelViewportRig.gd")
const _Terrain := preload("res://addons/voxel_path_b/HeightMapTerrain.gd")

var rig: Control
var terrain: MeshInstance3D
var elapsed: float = 0.0

func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	rig = _Rig.new()
	add_child(rig)
	terrain = _Terrain.new()
	rig.attach_terrain(terrain)

	# تسجيل الأصول وقراءة أسماء الأجزاء والـ Sockets والـ Clips الفعلية (بلا تخمين!)
	rig.batch.register_vsvox_asset("grizzly", "res://assets/grizzly_v2.vsvox")
	rig.batch.register_vsvox_asset("trooper", "res://assets/trooper.vsvox")
	var schema := rig.batch.get_asset_schema("trooper")
	print("Parts: ", schema["part_ids"], " Sockets: ", schema["socket_ids"], " Clips: ", schema["clips"])
	rig.set_camera(Vector3.ZERO, 0.0, 1.0, 42.8)

func _process(delta: float) -> void:
	var dt := minf(delta, 0.05)
	elapsed += dt
	var units: Array[Dictionary] = [
		{
			"id": "tank_0", "asset_id": "grizzly",
			"pos_vs": Vector3(-36.0, 0.0, terrain.sample_height(-36.0, 0.0)),
			"use_team": true, "team_color": Color(0.95, 0.76, 0.16), "selected": true,
		},
		{
			"id": "inf_0", "asset_id": "trooper",
			"pos_vs": Vector3(24.0, 0.0, terrain.sample_height(24.0, 0.0)),
			"clip": "walk", "clip_time": elapsed, "contact_ao": true,
			"use_team": true, "team_color": Color(0.24, 0.72, 0.98),
		},
	]
	rig.render_frame(units, {"sun_az_deg": 315.0, "sun_el_deg": 52.0, "shading_bands": 5, "hue_shift_strength": 0.38}, dt)
```
