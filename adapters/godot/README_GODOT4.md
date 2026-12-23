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

## Path B — Godot 4.3+ Spatial Ortho + RD Compute Drop-In SDK (`voxel_path_b/` — `.vsvox` v1)

لمشاريع الـ RTS الثقيلة أو التي تتطلب **فيزياء 6-DOF حقيقية (منحدرات، تعليق، رفع سبطانات)**، و**عمق لكل بكسل (`DEPTH`) بلا أخطاء فرز**، و**خبز حي للـ Impostors والظلال على الـ GPU عبر `RenderingDevice` Compute Shaders (`Forward+ / Mobile`)**:

> **تثبيت الحزمة داخل أي مشروع لعبة بأمر واحد:**
> ```bash
> python3 cli.py install-sdk --out ../my_rts_game/addons/voxel_path_b --clean
> ```
> وعند العمل مع **نماذج الذكاء الاصطناعي (`LLMs`)** وجّهها لقراءة ملف العقد المختصر **`addons/voxel_path_b/LLM_CONTRACT.md`** أولاً.

| الملف داخل `voxel_path_b/` | الدور |
| :--- | :--- |
| `LLM_CONTRACT.md` | عقد الـ LLMs المكثّف (`≤ 150` سطراً: `HARD INVARIANTS`، جداول `Schema`، بلوك `[rendering]`، مثال مشهد عامل، وأمر تحقق `--headless --quit-after 3`). |
| `VoxelViewportRig.gd` | **عقدة الغلاف الشاملة (`Control`)**: تدير Dual `SubViewport` بلا تأخر إطار (`EntityID` خطي HDR أولاً + `ArtPixel` مثبّت على مستوي الأرض `Texel-Snapped` + `Sharp-Bilinear AA`)، `VoxelOutlineCompositor`، `attach_terrain()` (متزامن تلقائياً عبر `mesh_rebuilt`)، `add_world_node()` التكراري للـ VFX، `screen_delta_to_world_pan()`، `screen_to_ground_vs()` (`Ray-March + 8-step Bisection`)، `pick_entity_at_screen()` / `query_entities_in_rect()`، والتدقيق الآلي `run_scene_audit()`. |
| `VoxelWorldBatch3D.gd` | منسّق المشهد الهجين مع ضخ `RenderingServer.multimesh_set_buffer` (`20 floats/instance`، `< 2 ms` لـ 150 وحدة)، ومجمّع فتحات `EntityID` كسول (`7-bit slot + 1-bit select`)، وتحذيرات تشخيص ذاتي لمرة واحدة، واستعلام `get_asset_schema()` و`resolve_sockets_world_vs()` (`pos/dir/quat`). |
| `VsvoxLoader.gd` | قراءة `.vsvox` v1 عبر `C++ zlib` (`< 5 ms` لمبنى `128×128×96`) وبناء `ImageTexture3D (RG8/RGBA8)` + `SkinTable`. |
| `VoxelAtlasLRU.gd` + `VoxelHandbackController.gd` | مدير `2048² Bucketed Slabs LRU` + آلة حالات `IMPOSTOR ↔ RAY_MARCH ↔ HANDBACK_SLEW` بـ Hysteresis واستثناء `Pure-Yaw` وتنظيف دوري للوحدات المدمّرة (`prune_stale`). |
| `VoxelRDComputeBaker.gd` + `rd/*.glsl` | شيدرات GLSL 450 Compute لخبز `2×RGBA8` Impostors و`R8` Sun-Relative Shadows + تجميع قناع الظلال الموحد `RG16F` داخل `Texture2DRD`. |
| `VoxelOutlineCompositor.gd` + `voxel_entity_id.gdshader` | `CompositorEffect` لحدود `EntityID` الموجَّهة بالعمق (`buffers.get_depth_layer`): `Z=0` كامل، صفر خطوط داخلية، وفصل نظيف داخل الأسراب المحدّدة بلا قضم للوحدة الأمامية. |
| `voxel_strategic_icon.gdshader` | تمريرة `9/9 Strategic Zoom Icon Melt` الإجرائية (`0.32 s` مع Hysteresis `0.42/0.48`): تُذيب `150–400` وحدة في **`1` Instanced Draw Call**. |
| `HeightMapTerrain.gd` + `terrain_pixel.gdshader` + `ChassisSpringODE.gd` | تضاريس تحليلية $O(1)$ مع `set_height_grid()` و`load_from_heightmap_image()` + فيزياء تعليق بالمُعامِل التحليلي المغلق (`20/60/144 Hz` حتمي، غلاف ليابونوف رتيب للنوم، `Squat & Dive`، ومثبّت برج `80%` بلا انجراف). |

### تشغيل المشهد التفاعلي واختبارات `G1–G8`

```bash
# فتح المشروع التفاعلي مباشرة في محرر Godot 4.3+ / 4.4+:
godot --path adapters/godot

# تشغيل بوابات التحقق الآلي G1–G8 بدون واجهة رسومية (CI / Headless):
godot --headless --quit --path adapters/godot --script res://vertical_slice/tests/verify_vertical_slice.gd
```

### مثال استخدام سريع لـ Path B عبر `VoxelViewportRig` (GDScript)

```gdscript
extends Control

const _Rig := preload("res://addons/voxel_path_b/VoxelViewportRig.gd")
const _Terrain := preload("res://addons/voxel_path_b/HeightMapTerrain.gd")

var rig: Control
var terrain: MeshInstance3D

func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	rig = _Rig.new()
	add_child(rig)
	terrain = _Terrain.new()
	rig.attach_terrain(terrain)

	# تسجيل الأصل وقراءة أسماء الأجزاء والـ Sockets الفعلية (بلا تخمين!)
	rig.batch.register_vsvox_asset("grizzly", "res://assets/grizzly_v2.vsvox")
	var schema := rig.batch.get_asset_schema("grizzly")
	print("Parts: ", schema["part_ids"], " Sockets: ", schema["socket_ids"])
	rig.set_camera(Vector3.ZERO, 0.0, 1.0, 42.8)

func _process(delta: float) -> void:
	var units: Array[Dictionary] = []
	for i in range(150):
		units.append({
			"id": "tank_%d" % i, # معرّف فريد ثابت إلزامي لكل وحدة!
			"asset_id": "grizzly",
			"pos_vs": Vector3((i % 15) * 36.0 - 250.0, int(i / 15) * 40.0 - 180.0, 0.0),
			"quat_vs": Quaternion.IDENTITY,
			"use_team": true,
			"team_color": Color(0.95, 0.76, 0.16),
			"selected": i < 3, # يدعم تحديد عدة وحدات معاً!
		})
	rig.render_frame(units, {"sun_az_deg": 315.0, "sun_el_deg": 52.0}, minf(delta, 0.05))
```
