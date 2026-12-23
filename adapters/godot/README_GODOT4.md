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

## Path B — Godot 4.3+ Spatial Ortho + RD Compute Adapter (`voxel_path_b/` — `.vsvox` v1)

لمشاريع الـ RTS الثقيلة أو التي تتطلب **فيزياء 6-DOF حقيقية (منحدرات، تعليق، رفع سبطانات)**، و**عمق لكل بكسل (`DEPTH`) بلا أخطاء فرز**، و**خبز حي للـ Impostors والظلال على الـ GPU عبر `RenderingDevice` Compute Shaders (`Forward+ / Mobile`)**:

| الملف | الدور |
| :--- | :--- |
| `voxel_path_b/VsvoxLoader.gd` | قراءة `.vsvox` v1 عبر `C++ PackedByteArray.decompress(COMPRESSION_DEFLATE)` (`< 10 ms` لمبنى `128×128×96`) وبناء `ImageTexture3D (FORMAT_RG8 / FORMAT_RGBA8)` + `SkinTable`. |
| `voxel_path_b/VoxelAtlasLRU.gd` | مدير `2048² Bucketed Fixed-Tile Slabs LRU` نقي على الـ CPU (`64/96/128/192/256 px` بدون تجزؤ) مع `Two-Stage Frustum Culling` ومفاتيح View-Relative / Sun-Relative (`0%` إبطال عند دوران الكاميرا). |
| `voxel_path_b/VoxelHandbackController.gd` | آلة حالات `IMPOSTOR <-> RAY_MARCH <-> HANDBACK_SLEW` مع Hysteresis (`0.35° / 0.15° + 80 ms`)، استثناء `Pure-Yaw` للمراوح والأبراج الأفقية، وانزلاق زاوية `0.15 s` + عداد `Chatter`. |
| `voxel_path_b/VoxelRDComputeBaker.gd` + `rd/*.glsl` | شيدرات GLSL 450 Compute لخبز `2×RGBA8` Impostors و`R8` Sun-Relative Shadows مباشرةً داخل `Texture2DRD` (صفر فساد sRGB/Tonemap) + تجميع قناع الظلال الموحد `RG16F` (محمي بـ `if rd != null` ليعمل بسلاسة في `--headless` و`Compatibility`). |
| `voxel_path_b/VoxelOutlineCompositor.gd` + `voxel_entity_id.gdshader` | `CompositorEffect` لرسم حدود السيليويت بتمريرة `EntityID` + `Depth` مزدوجة (`1-DC` عبر مشاركة نفس `MultiMesh` RIDs على الطبقة 2)، مما يعطي حدود تلامس `Z=0` كاملة وصفر خطوط بين أجزاء نفس الوحدة. |
| `voxel_path_b/voxel_strategic_icon.gdshader` | تمريرة `9/9 Strategic Zoom Icon Melt` الإجرائية (`0.32 s` مع Hysteresis `0.42/0.48`): تُذيب `150–400` وحدة عند البعد في **`1` Instanced Draw Call** لأيقونات تكتيكية (`0` أجزاء فوكسل و`0%` إبطال `LRU`). |
| `voxel_path_b/VoxelWorldBatch3D.gd` | منسّق المشهد الهجين مع ضخ بيانات `MultiMesh` بدفعة واحدة `RenderingServer.multimesh_set_buffer` (`20 floats/instance`، `< 2 ms` لـ 150 وحدة / 400 جزء)، وكشف تلقائي لـ `Reversed-Z` وارتداد Gate 4.1. |
| `vertical_slice/` + `project.godot` | مشهد اختبار فيزيائي RTS تفاعلي كامل (`Grizzly V2` بتعليق تحليلي `ChassisSpringODE` رباعي النقاط مع `Squat & Dive` ومثبّت برج `80%` بلا انجراف + `Gunship` + `Power Factory 128×128×96`) + بوابات التحقق الآلي `G1–G6`. |

### تشغيل المشهد التفاعلي واختبارات G1–G5

```bash
# فتح المشروع التفاعلي مباشرة في محرر Godot 4.3+ / 4.4+:
godot --path adapters/godot

# تشغيل بوابات التحقق الآلي G1–G5 بدون واجهة رسومية (CI / Headless):
godot --headless --quit --path adapters/godot --script res://vertical_slice/tests/verify_vertical_slice.gd
```

### مثال استخدام سريع لـ Path B (GDScript)

```gdscript
extends Node3D

@onready var batch: VoxelWorldBatch3D = $VoxelWorldBatch3D

func _ready() -> void:
	# تحميل .vsvox v1 مع df_zlib / grid_zlib مسبق الحساب (<10ms لمبنى ضخم)
	var asset := batch.register_vsvox_asset("tank", "res://vertical_slice/assets/grizzly_v2.vsvox")
	print("Loaded .vsvox in %.2f ms (parts=%d)" % [asset["load_ms"], asset["parts"].size()])

	# تحديث 150 وحدة عبر التحديث الهجين الكامل (LRU + Handback + RD Compute + Bulk 20-float MultiMesh)
	var units: Array[Dictionary] = []
	for i in range(150):
		units.append({
			"id": "tank_%d" % i,
			"asset_id": "grizzly",
			"pos_vs": Vector3((i % 15) * 36.0, int(i / 15) * 40.0, 0.0),
			"quat_vs": Quaternion.IDENTITY,
			"scale": 1.0,
		})
	var tel := batch.update_frame(units, {"art_w": 480, "art_h": 270}, {}, 1.0 / 60.0)
	print("Draw Calls: %d | MultiMesh Pack: %.2f ms" % [tel["draw_calls_total"], tel["pack_ms"]])
```
