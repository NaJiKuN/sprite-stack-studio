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

## Path B — Godot 4.2+ Spatial Ortho Adapter (`voxel_path_b/` — `.vsvox` v1)

لمشاريع الـ RTS الثقيلة أو التي تتطلب **فيزياء 6-DOF حقيقية (منحدرات، تعليق، رفع سبطانات)**، و**عمق لكل بكسل (`DEPTH`) بلا أخطاء فرز**، و**Instanced OBB Ray-Marching**:

| الملف | الدور |
| :--- | :--- |
| `voxel_path_b/VsvoxLoader.gd` | قراءة `.vsvox` v1 عبر `C++ PackedByteArray.decompress(COMPRESSION_DEFLATE)` (`< 10 ms` لمبنى `128×128×96`) وبناء `ImageTexture3D (FORMAT_RG8 / FORMAT_RGBA8)` + `SkinTable`. |
| `voxel_path_b/VoxelWorldBatch3D.gd` | إدارة `MultiMeshInstance3D` في كاميرا `Camera3D` أورثوغرافيّة مع كشف تلقائي لـ **Reversed-Z** (`Forward+/Mobile` مقابل `Compatibility`)، وحساب `Asymmetric Shadow Overscan` وارتداد `6-DOF`. |
| `voxel_path_b/voxel_impostor.gdshader` | شيدر `spatial` للـ `2×RGBA8` Impostors مع استعادة `12-bit Local Z-Height` وكتابة `DEPTH` وقراءة ظل Hardware Z-Buffer بإسقاط `+ Z_w · k_throw`. |
| `voxel_path_b/voxel_raymarch.gdshader` | شيدر `spatial` لتنفيذ `Strict Single-Axis 3D DDA + Exact Integer L∞ Jump` + تظليل المقطع الداخلي `interior_rgb` عند `Z-Cutaway`. |

### مثال استخدام سريع لـ Path B (GDScript)

```gdscript
extends Node3D

@onready var batch: VoxelWorldBatch3D = $VoxelWorldBatch3D

func _ready() -> void:
	# تحميل .vsvox v1 مع df_zlib / grid_zlib مسبق الحساب (<10ms لمبنى ضخم)
	var asset := batch.register_vsvox_asset("tank", "res://assets/tank/tank.vsvox")
	print("Loaded .vsvox in %.2f ms (parts=%d)" % [asset["load_ms"], asset["parts"].size()])

	# تمرير 100 وحدة في 1 MultiMesh Draw Call لكل نوع قطعة فريد
	var units: Array[Dictionary] = []
	for i in range(100):
		units.append({
			"asset_id": "tank",
			"pos_vs": Vector3((i % 10) * 44.0, int(i / 10) * 48.0, 0.0),
			"quat_vs": Quaternion.IDENTITY,
			"scale": 1.0,
		})
	var draw_calls := batch.update_instances(units)
	print("Active Instanced OBB Draw Calls: %d" % draw_calls)
```
