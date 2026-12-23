# خطة التطوير الشاملة لمحرك وأداة VoxelStack Studio (الإصدار المستهدف v1.0)
## استنباط وتحليل معمارية *Tiberian Worlds* وتصميم البنية الهجينة ثنائية الوضع (`Dual-Mode Voxel Engine`)

> **الحالة:** **العقد الهندسي المجمّد وخطة التطوير (`Contract-Freeze v1.0-rc2`)** — تم إغلاق جميع الثغرات الرياضية والفيزيائية والعتادية السبع، وجاهز لـ `Atomic Contract Commit` وبدء خطة المرحلة `0A`.  
> **نقطة الأساس في المستودع:** `VoxelStack Studio v0.01` (فرع `voxel_engine_development_plan`) — [README.md](file:///root/.gemini/antigravity-cli/worktrees/sprite_stack_studio/voxel_engine_development_plan/README.md)  
> **النطاق:** استوديو صناعة وخبز الأصول (`engine/` + `frontend/`) + حزمة تشغيل قابلة للدمج (`runtime/` WebGL2 + `adapters/godot/` Godot 4) + بيئة اختبار تفاعلية (`Sandbox`).

---

## ملخص القرارات المعمارية المجمّدة

| المحور | القرار المعتمد | المبدأ الهندسي الحاكم |
| :--- | :--- | :--- |
| **1. الهوية المعمارية** | **ثنائي الوضع (`Dual-Mode`) بنواة فوكسل موحّدة:** المسار `A` (`Classic Z-Stack`) + المسار `B` (`Hybrid Impostor + On-Demand 6-DOF 3D SDF Ray-March`) | نواة بيانات واحدة (`.vsvox`) تغذي مسارَين بلا تكرار أو فخ تحويل الاستوديو لمحرك لعب RTS كامل |
| **2. أولوية المنصات** | **عقد ثنائي ورياضي محايد أولاً** ← تنفيذ **WebGL2** كمرجع قياسي وترقية `viewer3d.js` ← نقل مختبر إلى **Godot 4 Spatial Ortho** | إغلاق حلقة WYSIWYG وتفادي ضريبة التعديل المزدوج، مع حماية مبكرة من فخاخ `GL_MAX` و `EXT_float_blend` و `Reversed-Z` |
| **3. استراتيجية الخبز والـ Atlas** | **مصدر شيدر GPU واحد (`Strict Single-Axis 3D DDA + L∞`):** خبز حي عند الطلب بـ `MRT` في `View-Relative Space` داخل صفحات `2048² LRU` بمخصّص `Bucketed Fixed-Tile Slabs` + تصدير `Offline Snapshot` للأصول الثابتة | قانون التطابق الصفري (`Zero-Pop Handback`)، **`0%` إبطال للـ Atlas عند دوران الكاميرا**، **`0%` تجزؤ ذاكرة**، وإلغاء صيانة Rasterizer ثانٍ |
| **4. بنية `.vsvox` و `2×RGBA8`** | `Grid3D` بصيغة `RG8 UNORM` افتراضياً (`RGBA8` تلقائياً فوق `65,279` فوكسل قشري) + علم اختياري **`df_zlib`** (لتحميل Godot 4 في `< 5 ms`) + `interior_rgb` + `SkinTable 2×RGBA8` كامل الألوان (`OctNormal + 4/4/4 Team/Emissive/MatID`) | كثافة L1 Cache أعلى بـ `4×`، توافق أصيل مع `ImageTexture3D`، منع تجمّد GDScript، وحماية تدرج `Baked AO` قبل `Oklab Palette Lock` |
| **5. خط الرندرة والميزات الأساسية مقابل المؤجلة** | **أساسي:** `Low-Res 1:1 Art-Pixel FBO`، `Instanced OBB Ray-Marching` بالنوع، `1-Byte EntityID` لـ `1-DC Outline`، ظلال `RG8 Max-Height` بإسقاط `+ Z_w·k_throw` و `Asymmetric Overscan` و `G=0` للأرضية و `Z_shadow_max` ثابت، إضاءة ديناميكية + `Socket Lights` + `Bloom`، أدوات استوديو `Path B`، و `Two-Stage Frustum Culling`. **مؤجل/اختياري:** `Strategic Icon Melt` (Hook فقط) و `Upside-Down Water Reflections`. | منع `Mixel Pop` و `Self-Shadowing Acne` و `Atlas Thrashing` من الجذر، مع فصل صارم عن أنظمة التضاريس واللعب للّعبة المضيفة |

---

## القسم 1 — العقد الهندسي المجمّد ومعايير التحقق (`Contract-Freeze Gate`)

> [!IMPORTANT]
> **مرجع التجميد (`Contract-Freeze v1.0-rc2`):** تمثل البوابات الأربع التالية وجدول **V1–V8** العقد الرياضي والثنائي الصارم الذي تبني عليه كل من `engine/` و `runtime/` و `adapters/godot/`. أي تغيير لاحق يجب أن يمر بتحديث صريح لهذا القسم أولاً.

### البوابة 1: العقد الثنائي لـ `.vsvox` وتخطيط البتّات الموحّد `2×RGBA8`

#### 1.1 تخطيط `Impostor Atlas` (صفحات `2048 × 2048`، 64 بت / بكسل = `32 MB` للصفحة)
تُفهرس كل خلية Impostor في الـ `LRU Atlas` بالزاوية **النسبية للكاميرا فقط** $\theta_{\text{rel}} = (\theta_{\text{world}} - \psi_{\text{cam}}) \bmod 360^\circ$ وزاوية الارتفاع $E_{\text{cam}}$ المكمّاة (`0.5°`)، وتُخبَز عبر `MRT Attachment 0` و `Attachment 1`:

| التكتشر | القناة | البتّات | المحتوى والدلالة |
| :--- | :---: | :---: | :--- |
| **`Tex0` (`RGBA8`)** | `R, G, B` | `24` | `Albedo × eff_AO` بفضاء sRGB (حيث `eff_AO = 1.0` للفوكسلات المضيئة `Emissive` تطابقاً مع [maps.py](file:///root/.gemini/antigravity-cli/worktrees/sprite_stack_studio/voxel_engine_development_plan/engine/maps.py#L753-L756)) |
| **`Tex0` (`RGBA8`)** | `A` | `8` | `Height_Lo[7:0]` — البتّات الثمانية الدنيا من الارتفاع المحلي `H12` |
| **`Tex1` (`RGBA8`)** | `R, G` | `16` | **View-Relative Octahedral Unit Normal** ($\mathbf{N}_{\text{viewRel}} = R_z(\theta_{\text{rel}})\mathbf{N}_{\text{local}}$، `8+8` بت، دقة `< 0.5°` على كامل الكرة) |
| **`Tex1` (`RGBA8`)** | `B` | `8` | `[7..4]: TeamMask (4-bit, 0..15)` \| `[3..0]: Emissive (4-bit, 0..15)` |
| **`Tex1` (`RGBA8`)** | `A` | `8` | `[7..4]: MaterialID (4-bit, 0..15)` \| `[3..0]: Height_Hi[11:8]` |

* **ميزة التخزين في الفضاء النسبي للكاميرا (`View-Relative Normal`):** بدلاً من تخزين الـ Normal في فضاء العالم (الذي يبطل `100%` من صفحات الـ `2048² LRU Atlas` عند كل دوران للكاميرا)، تُدوَّر متجهة الشمس $\mathbf{L}_{\text{sun}}$ ومواضع أضواء الـ `Sockets` النشطة (`≤ 32`) عكسياً بزاوية $-\psi_{\text{cam}}$ **مرة واحدة فقط لكل إطار على الـ CPU** قبل رفعها للـ `UBO`. كما يكتب الـ `Live Ray-Marcher` أيضاً $\mathbf{N}_{\text{viewRel}} = R_z(-\psi_{\text{cam}}) R(\mathbf{q}_{\text{world}}) \mathbf{N}_{\text{local}}$. النتيجة: **`0%` إبطال لصفحات الـ Impostor Atlas** (ولخلايا الظل المفهرسة بـ $\theta_{\text{world}} - \text{sunAz}$) عند دوران الكاميرا الحر.
* **توثيق مقايضة `Emissive 4-bit` مقابل `v0.01`:** في المسار الكلاسيكي `v0.01` (`Path A`) تحمل خريطة `emissive.png` لون إشعاع مستقلاً (`RGB`)، بينما في `Path B (2×RGBA8)` يُخصّص `4-bit` لشدة الإشعاع التي تشعّ نفس لون البكسل `Tex0.RGB` (المعفى من الـ `AO` والتظليل الاتجاهي). ونظراً لأن [maps.py](file:///root/.gemini/antigravity-cli/worktrees/sprite_stack_studio/voxel_engine_development_plan/engine/maps.py#L776) يبني بالفعل `emissive_rgba.rgb = base_rgb * emissive_mask`، فإن **100% من أصول الاستوديو تتطابق تماماً**، مع بقاء `emissive.png` المستقلة متاحةً في `Path A` لمن يرغب في طلاء لون إشعاع مخالف للألبيدو.

**فك الترميز المحمول (`WebGL2 GLSL ES 3.00` و `Godot 4 Shading Language`):**
```glsl
int h_lo   = int(round(tex0.a * 255.0));
int meta_a = int(round(tex1.a * 255.0));
int meta_b = int(round(tex1.b * 255.0));

int h12 = ((meta_a & 15) << 8) | h_lo;   // 0 = شفاف (discard)، 1..4095 = ارتفاع محلي
if (h12 == 0) discard;

float local_z_phys = z_min_part + float(h12 - 1) * HEIGHT_QUANT_STEP; // 0.125 فوكسل => مدى 511.75 فوكسل
float team_w       = float((meta_b >> 4) & 15) / 15.0;
float emissive_w   = float(meta_b & 15) / 15.0;
int   material_id  = (meta_a >> 4) & 15;
```
* **ثابت تكميم الارتفاع:** `HEIGHT_QUANT_STEP = 0.125` وحدة فوكسل فيزيائية (`1/8` فوكسل)، ما يمنح مدى رأسياً يصل إلى `511.75` فوكسل بخطأ عمق أقصى $\le 0.09$ فوكسل عند زاوية كاميرا $E = 45^\circ$.

#### 1.2 تخطيط الحجم ثلاثي الأبعاد على الـ GPU (`Grid3D` + `SkinTable 2D`)
يُفصل الحجم ثلاثي الأبعاد إلى طبقتين لتعظيم كثافة الكاش (`4×` في حلقة الهواء) وتقليص الـ VRAM بنسبة **70–85%**:

1. **`Grid3D` (`sampler3D` / `ImageTexture3D` بفلتر `NEAREST` بلا Mipmaps):**
   - **الوضع الافتراضي (`RG8 UNORM` — بايتان/فوكسل، للأجزاء حتى `65,279` فوكسل قشري):**
     $$v_{16} = \operatorname{round}(r \cdot 255) + 256 \cdot \operatorname{round}(g \cdot 255) \in [0..65535]$$
     - $v_{16} = 0$: **فوكسل داخلي مصمت (`Interior`)** — غير ملامس للهواء؛ لا يملك صفاً في `SkinTable`، ويُظلّل عند `Z-Cutaway / Re-stack` باستخدام `interior_rgb` الخاص بالجزء (البوابة 2.3).
     - $v_{16} \in [1..255]$: **هواء فارغ**، وقيمته هي بالضبط مسافة تشيبيشيف $d = D_\infty \in [1..255]$ إلى أقرب فوكسل قشري.
     - $v_{16} \in [256..65535]$: **إصابة قشرة (`Skin Hit`)** بفهرس $\text{idx} = v_{16} - 256 \in [0..65279]$.
   - **الوضع الموسّع التلقائي (`RGBA8 UNORM` — للأجزاء التي تتجاوز `65,279` فوكسل قشري):**
     - `R` = علامة + `L∞` (`0` = داخلي، `1..254` = هواء $D_\infty$، `255` = إصابة قشرة)، و `G, B, A` = فهرس `24-bit` في `SkinTable` (حتى `16.7M` فوكسل قشري).
2. **`SkinTable 2D` (`2 × RGBA8` بعرض ثابت `W_tbl = 1024`، صفوف `ceil(N_skin / 1024)`، فلتر `NEAREST`):**
   - `SkinTex0.RGB` = `Albedo × eff_AO`، `SkinTex0.A` = `0xFF` (محجوز).
   - `SkinTex1.RG` = **Part-Local Octahedral Normal** (متجه وحدة فيزيائي محلي قبل دوران القطعة).
   - `SkinTex1.B` = `[Team4 | Emissive4]`، `SkinTex1.A` = `[MatID4 | 0x0]`.

#### 1.3 حاوية القرص الثنائية `.vsvox` (الإصدار `1` — Little-Endian)
```text
[Header: 64 bytes]
  magic[4]            = "VSVX"
  version             = uint16 (1)
  flags               = uint16
                        // bit0 (0x0001): zlib_compressed
                        // bit1 (0x0002): has_palette_lock
                        // bit2 (0x0004): has_offline_impostor
                        // bit3 (0x0008): has_precomputed_df   (اختياري: افتراضي لتصدير Godot 4 والمباني > 64³)
                        // bit4 (0x0010): has_true_underside   (true لأصول .vox/.glb، و false لـ 4-View)
  part_count          = uint16
  socket_count        = uint16
  canonical_w,d,h     = uint16 × 3
  canonical_dz        = float32      // السُمك الفيزيائي لكل شريحة Z (تطابقاً مع metadata.json)
  default_elev_deg    = float32      // مثلاً 45.0 أو 42.8
  material_lut_offset = uint32       // جدول 16 مادة (Roughness, Specular, Metallic, Fresnel)
  parts_table_offset  = uint32
  sockets_offset      = uint32
  reserved            = 24 bytes (0)

[Per-Part Record (× part_count)]
  part_id_hash, parent_idx, grid_w, grid_d, grid_z, pivot_xyz (float32×3), attach_xyz (float32×3)
  z_min_phys, z_max_phys, motion_spec, recoil_spec, grid_mode (0=RG8, 1=RGBA8)
  interior_rgb (uint8×3), caster_layer_default (0=GROUND, 1=ELEVATED)
  occ_bitmask_rle_zlib   // قناع الوجود 1-bit مضغوط (حجم نموذجي 3–18 KB)
  df_zlib_len, df_zlib   // (موجود فقط عند bit3=1) حقل L∞ المضغوط بـ zlib (~15–40 KB لمبنى 128×128×96 => فك < 5 ms بـ C++ في Godot 4)
  skin_count             // عدد فوكسلات القشرة الملامسة للهواء (6-connected air neighbors)
  skin_tex0_rgb_zlib     // (skin_count × 3 bytes)
  skin_tex1_rgba_zlib    // (skin_count × 4 bytes)
```

---

### البوابة 2: حقل المسافة `Chebyshev L∞` + `Strict Single-Axis 3D DDA` المقاوم لـ `canonical_dz`

#### 2.1 إثبات عدم تشوّه قفزات `L∞` مع `z_scale` و `canonical_dz` في حركة `6-DOF`
لأي شعاع في فضاء العالم $(\mathbf{O}_w, \mathbf{D}_w)$ وقطعة بوضعية 6-DOF $(\mathbf{T}_w, \mathbf{q}_w, s_w)$ وسُمك رأسي $\Delta z = \text{canonical\_dz} \cdot (z_{\text{scale}} / z_{\text{scale,base}})$:
1. نحوّل الشعاع **أولاً** إلى الفضاء المحلي الفيزيائي للقطعة، ثم نقسم المحور $Z$ على $\Delta z$ للانتقال إلى **فضاء فهارس الشبكة الصحيح (Integer Index Space)**:
   $$\mathbf{o}_g = \operatorname{diag}\!\left(1, 1, \frac{1}{\Delta z}\right) \cdot \left(\frac{1}{s_w} R(\mathbf{q}_w)^{-1}(\mathbf{O}_w - \mathbf{T}_w)\right) + \mathbf{P}_{\text{grid}}$$
   $$\mathbf{d}_g = \operatorname{normalize}\!\left(\operatorname{diag}\!\left(1, 1, \frac{1}{\Delta z}\right) \cdot \left(R(\mathbf{q}_w)^{-1}\mathbf{D}_w\right)\right)$$
2. لأن حقل المسافة $D_\infty(i,j,k) = \min_{(i',j',k')\in S}\max(|i-i'|,|j-j'|,|k-k'|)$ معرّف **حصراً في فضاء الفهارس**، فإنه عند أي خلية هواء $(i,j,k)$ ذات $d = D_\infty \ge 2$ يكون المكعب المستمر الآتي **خالياً برهانياً بنسبة 100%** من أي فوكسل صلب مهما كانت قيمة $\Delta z$ أو زاوية الميلان $\mathbf{q}_w$:
   $$B_{\text{empty}}(i,j,k,d) = [i - d + 1,\; i + d] \times [j - d + 1,\; j + d] \times [k - d + 1,\; k + d]$$
3. **تصحيح الـ Normal الفيزيائي عند الخبز:** عند حساب `compute_sdf_normals` في [maps.py](file:///root/.gemini/antigravity-cli/worktrees/sprite_stack_studio/voxel_engine_development_plan/engine/maps.py#L64-L98)، يُقسم التدرج الرأسي $g_z$ على $\Delta z$ قبل التطبيع لتصبح المتجهات المحفوظة في `SkinTable` متجهات وحدة فيزيائية حقيقية لا تحتاج تصحيحاً متباين الخواص (`Inverse-Transpose`) داخل شيدر التشغيل.

#### 2.2 إلزام `Strict Single-Axis 3D DDA` وقفزة `L∞` الصحيحة (ضد ثغرة `45°` والانزلاق العائم)
> [!WARNING]
> **حظر قاطع على الـ Branchless DDA متعدد المحاور:** أسلوب `step(tMax.xyz, tMax.yzx)` يحرّك محورَين معاً عندما يتساوى `tMax.x == tMax.y` عند الكاميرا الأيزومترية (`Yaw = 45°, Pitch = 45°`)، ما يسبب **قفزاً قطرياً (`Diagonal Teleport`)** يخترق جداراً بسمك 1 فوكسل أو يُدخل الشعاع مباشرةً إلى فوكسل داخلي (`v == 0`).

1. **خطوة الـ DDA الصارمة عند $d = 1$ (تحريك محور واحد فقط في كل تكرار):**
   ```glsl
   // Strict Single-Axis Tie-Break: crosses exactly one 6-connected face per step
   if (tMax.x <= tMax.y && tMax.x <= tMax.z) {
       t = tMax.x;  c.x += stepDir.x;  tMax.x += tDelta.x;
   } else if (tMax.y <= tMax.z) {
       t = tMax.y;  c.y += stepDir.y;  tMax.y += tDelta.y;
   } else {
       t = tMax.z;  c.z += stepDir.z;  tMax.z += tDelta.z;
   }
   ```
2. **قفزة الـ `L∞` Slab الصحيحة عند $d \ge 2$ (صفر `ε` عائمة عشوائية، صفر حلقات لا نهائية):**
   - احسب حدود الخروج البعيدة للمكعب الفارغ $B_{\text{empty}}$ على كل محور: `bFar[a] = (stepDir[a] > 0) ? (c[a] + d) : (c[a] - d + 1)`.
   - احسب معامل الخروج `tExit[a] = (abs(d_g[a]) > 0.0) ? (float(bFar[a]) - o_g[a]) * invDir[a] : INF`.
   - اختر محوراً فائزاً واحداً `winAxis` بأصغر `tExit` (كسر تعادل صارم `X → Y → Z`)، ثبّت `t = max(t, tExit[winAxis])`، انقل الإحداثي الصحيح للمحور الفائز مباشرةً إلى `c_new[winAxis] = bFar[winAxis] + (stepDir[winAxis] < 0 ? -1 : 0)`، احسب الإحداثيين الآخرين بـ `clamp(int(floor(o_g[a] + t * d_g[a])), c[a] - (d - 1), c[a] + (d - 1))`، ثم أعد تهيئة `tMax` من الخلية الصحيحة `c_new`. بهذا يُضمن تقدّم رتيب صارم (`Strictly Monotonic`) دون أي تعليق على الأشعة المماسّة.

#### 2.3 قواعد الفوكسل الداخلي (`v == 0`)، `Z-Cutaway`، `Re-stack`، و `slice_spread`
* **المقطع الداخلي (`v == 0`):** إذا قطع الشعاع مستوى `z == visibleZ` وأصاب فوكسلاً داخلياً مصمتاً (`v == 0`)، يُظلَّل باستخدام `interior_rgb` المخزّن في رأس الجزء (متوسط لون القشرة مُعتّماً `0.55×`) مع متجه عمودي محلي `(0, 0, +1)` و `MatID = Matte` و `Emissive = 0` — مع بقاء `SkinTable` محصورةً 100% في فوكسلات القشرة.
* **تأثير البناء والهدم `Re-stack` (`spacing ∈ (0, 1]`):** يعمل أصلياً في `Path B` عبر تقليص السُمك الفعّال $\Delta z_{\text{eff}} = \text{canonical\_dz}\cdot\text{spacing}$ (مع قطع `visibleZ` عند تفعيل `progressiveReveal`)، وهو آمن 100% مع قفزات `L∞` لأنها تعمل في فضاء الفهارس.
* **وضع التفكيك المتباعد (`Exploded Slice Spread > 1.0`):** لا يُخلط أبداً مع قفزات `L∞`؛ يُحصر صراحةً في **`Path A` (`Classic Z-Stack`)** (أو يعطّل قفزات `L∞` ويقطع شرائح منفصلة داخل معاينة الاستوديو فقط).

#### 2.4 بناء حقل `L∞` خطياً $O(N)$ مقابل التحميل الفوري بـ `df_zlib`
> **تحذير رياضي مجمّد:** التمرير المنفصل القائم على `+1` يحسب مسافة مانهاتن $L_1 \ge L_\infty$ وهو **خطأ قاتل** يسبب Tunneling للشعاع!

* **عند `has_precomputed_df == 0` (الويب المضغوط لأصغر حجم ملف):** يُبنى الحقل عند التحميل بخوارزمية **`2-Pass Exact 26-Neighbor Sweep`** (`In-Place`، صفر ذاكرة إضافية): تهيئة `0` للقشرة الصلبة و `255` للهواء ← تمرير أمامي ($z, y, x$ تصاعدياً عبر الـ 13 جاراً السببيين بـ `min(cur, n + 1)`) ← تمرير خلفي ($z, y, x$ تنازلياً عبر الـ 13 جاراً اللاحقين) ← إعادة وسم الداخل بـ `0`. يضمن مسار الـ 26-جار الأقصر في $\mathbb{Z}^3$ التطابق الرياضي الكامل مع $D_\infty$ في `< 1.5 ms` لوحدة `64×64×48` في JS JIT.
* **عند `has_precomputed_df == 1` (افتراضي لـ Godot 4 وللمباني `> 64³`):** تُفك كتلة `df_zlib` مباشرةً عبر `C++ zlib` المدمج في Godot 4 (`PackedByteArray.decompress()`) في **`< 5 ms`** (بالمقارنة مع `3–6 s` تجمّد في GDScript الصافي!) دون أي `GDExtension`.

---

### البوابة 3: معادلة التكافؤ العمقي، قناع الظلال ثلاثي الأبعاد، وخط الـ `1:1 Art-Pixel`

#### 3.1 استعادة العمق والموضع الثلاثي الأبعاد من `12-bit Local Z-Height`
للكاميرا الأورثوغرافيّة بزاوية Yaw $\psi$ وزاوية ارتفاع $E \in [15^\circ..85^\circ]$ (متجهة الكاميرا $\mathbf{c}_{\text{toCam}} = (\sin\psi\cos E,\; \cos\psi\cos E,\; \sin E)$، ومحور الشاشة الرأسي للأعلى $\mathbf{v}_{\text{up}} = (-\sin\psi\sin E,\; -\cos\psi\sin E,\; \cos E)$):
- كل نقطة إصابة $\mathbf{p}_w = \mathbf{p}_{\text{pivot}} + \Delta\mathbf{p}$ تحقق علاقة الإسقاط الشاشي $\Delta s_y = -\Delta y_{\text{cam}}\sin E + \Delta z\cos E$.
- وبما أن خلية الـ Impostor تخزّن $\Delta z = h_{\text{loc}}$ مباشرةً بدقة `12-bit`:
  $$\Delta y_{\text{cam}} = \frac{\Delta z\cos E - \Delta s_y}{\sin E}, \qquad d_{\text{cam}} = d_{\text{pivot}} + \frac{\Delta z - \Delta s_y\cos E}{\sin E} \equiv d_{\text{pivot}} + \Delta y_{\text{cam}}\cos E + \Delta z\sin E$$
- تمنح هذه الصيغة الواحدة: (1) تطابقاً عمقياً تاماً مع `Live 3D DDA`، (2) إعادة بناء الموضع الثلاثي الأبعاد $\mathbf{p}_w = (X_w, Y_w, Z_w)$ لأضواء الـ `Socket Point Lights`، و (3) الارتفاع العالمي $Z_w = Z_{\text{pivot}} + \Delta z$ لفحص قناع الظلال.

#### 3.2 محوّل العمق والإحداثيات المحايد (5 أسطر لكل محرك)
* **اصطلاح المحاور الموحد في `.vsvox` (تطابقاً مع [types.py](file:///root/.gemini/antigravity-cli/worktrees/sprite_stack_studio/voxel_engine_development_plan/engine/types.py#L46-L52)):** `+X` يمين، `+Y` أمام/باتجاه الكاميرا، `+Z` أعلى ← التحويل إلى فضاء **Godot 4 (`Y-up`, Right-Handed)** بتبديل واحد ثابت: `(x, y, z)_vsvox → (x, z, y)_godot`.
* بفرض مدى عمق الكاميرا $[d_{\text{far}}, d_{\text{near}}]$ ونسبة العمق الخطية $u = \operatorname{clamp}\!\left(\frac{d_{\text{near}} - d_{\text{cam}}}{d_{\text{near}} - d_{\text{far}}},\; 0,\; 1\right)$:
  - **WebGL2 (`OpenGL Standard-Z`, `LESS`):** `gl_FragDepth = u;`
  - **Godot 4.3+ Forward+/Mobile (`Reversed-Z`, `GREATER`):** `DEPTH = 1.0 - u;` (مع كشف تلقائي لـ Compatibility عبر `u_reversed_z`).

#### 3.3 قناع الظلال ثلاثي الأبعاد الموحّد (`Max-Height Shadow Map`)
لضمان انطباق ظل الطائرات بدقة 1 بكسل فوق المباني المرتفعة ومنع الـ `Self-Shadowing Acne` وهدر الـ Fillrate:

1. **إسقاط بكسل السطح على مستوي الأرض (متوافق إشارياً مع `computeShadowThrowVector` في [sprite_stack_runtime.js](file:///root/.gemini/antigravity-cli/worktrees/sprite_stack_studio/voxel_engine_development_plan/runtime/sprite_stack_runtime.js#L2831-L2854)):**
   $$\mathbf{k}_{\text{throw}} = \left(-\frac{l_x}{l_z},\; -\frac{l_y}{l_z}\right), \qquad (X_{\text{proj}}, Y_{\text{proj}}) = (X_w, Y_w) + Z_w \cdot \mathbf{k}_{\text{throw}}$$
   وبالإزاحة الشاشية الأورثوغرافية (بإحداثيات كانفاس `Y-down`، حيث `+Z` للأعلى):
   $$\Delta s_x = Z_w \cdot k_{x,\text{cam}}, \qquad \Delta s_y^{\text{down}} = Z_w \cdot \left(k_{y,\text{cam}}\sin E + \cos E\right)$$
   *(حدّ $+\cos E$ ضروري حتى عند الشمس العمودية $\mathbf{k}_{\text{throw}} = 0$ لأن سطح المبنى مرسوم أعلى من قاعدته بمقدار $Z_w\cos E$).*
2. **فصل توسيع `Frustum Culling` عن `Asymmetric Overscan` للـ FBO (توفير `~65%` Fillrate):**
   - **الطائرات خارج الشاشة التي تسقط ظلها داخل الشاشة:** لا تحتاج بكسلات FBO إضافية، بل **توسيع حدود الـ Frustum Culling في تمريرة الظل فقط** باتجاه الشمس ($-\mathbf{k}_{\text{throw}}$) بمقدار $Z_{\text{air,max}} \cdot |\mathbf{k}_{\text{throw}}|$.
   - **فحص أسطح المباني القريبة من حافة الشاشة:** نضيف **Asymmetric Overscan** على الجانب الفعّال فقط وبناءً على أقصى ارتفاع مبانٍ مرئية **`Z_struct_max`** (مثلاً `64–96` فوكسل، وليس `Z_air_max`):
     - الأفقي (على جهة إشارة $k_{x,\text{cam}}$ فقط، والجهة المقابلة `0`): `padX = min(128, ceil(Z_struct_max * |k_{x,cam}|))`
     - الرأسي (على جهة إشارة $k_{y,\text{cam}}\sin E + \cos E$ فقط — غالباً أسفل الشاشة — والجهة المقابلة `0`): `padY = min(128, ceil(Z_struct_max * |k_{y,cam}·sin(E) + cos(E)|))`
3. **قواعد الكتابة والفصل بين الأرضي والجوي + ثبات `Z_shadow_max` + حارس WebGL2:**
   - **الأجسام الأرضية (`caster_layer == GROUND`):** تكتب **`R = 1.0, G = 0.0`** ← تعتّم الأرضية (`Z_w == 0`) فقط، ما يُلغي الـ `Self-Shadowing Acne` جذرياً على الجدران والمنحدرات (تطابقاً مع فيديو `7.mp4` حيث ظلال المباني والدبابات حمراء صافية `G = 0`).
   - **المُسقِطات المرتفعة/الجوية (`caster_layer == ELEVATED`):** تكتب **`R = 1.0, G = clamp(Z_caster / Z_shadow_max, 1/255, 1.0)`**.
   - **ثبات `Z_shadow_max`:** قيمة ثابتة لكل مشهد/Preset (الافتراضي **`256.0` فوكسل** ← خطوة `1.0` فوكسل بـ `RG8`) لمنع `8-bit Quantization Shimmer` وضمان حتمية الإطارات.
   - **صيغة الـ FBO في WebGL2 و Godot 4:**
     - **في WebGL2:** الافتراضي الصارم هو **`RG8` + `gl.blendEquation(gl.MAX)`** (`WebGL2 Core 100%` بلا أي امتدادات). لا تُفعّل الترقية الاختيارية إلى `RG16F` إلا بشرط تحقق **الامتدادين معاً (`EXT_color_buffer_float && EXT_float_blend`)** وعند وجود حاجة فعلية (`Z_shadow_max > 256` أو جسور متعددة الطوابق متقاربة).
     - **في Godot 4:** قناع أرضي `R8` + `SubViewport` أورثوغرافي للمُسقِطات المرتفعة يكتب ارتفاعها في **Hardware Z-Buffer (24-bit)** كعملية `MAX` مجاناً دون `BLEND_OP_MAX`.
4. **قواعد القراءة في شيدر الإضاءة:**
   - **للأرضية (`Z_w == 0`):** عتّم بنسبة `u_shadow_strength` (`0.58` افتراضياً) إذا تحقق `shadowMask(uv_ground).R > 0.5`.
   - **لأي سطح مرتفع (`Z_w > 0`):** حوّل $(X_{\text{proj}}, Y_{\text{proj}}, 0)$ إلى `uv_shadow` ثم عتّم فقط إذا تحقق:
     $$(\text{shadowMask.G} > 0.0) \;\land\; \left(Z_w < \text{shadowMask.G} \cdot Z_{\text{shadow\_max}} - \varepsilon_{\text{bias}}\right)$$

#### 3.4 خط الرندرة `Low-Res 1:1 Art-Pixel FBO` وبايت `EntityID (R8UI)` (منع `Mixel Pop` والـ `Outline` النظيف)
```mermaid
flowchart LR
    subgraph ART["Low-Res 1:1 Art-Pixel FBO (1 horiz voxel = 1 RT px)"]
        P1["Instanced Impostors (Color + Depth + EntityID R8UI)"] --> P3["1-DC EntityID+Depth Outline"]
        P2["Instanced OBB Live Ray-March (Same RT + Depth + EntityID)"] --> P3
        P3 --> P4["Optional Oklab 3D-LUT Lock"]
    end
    subgraph DISP["Display Swapchain (Native 1080p/4K)"]
        P4 -->|"NEAREST / Crisp Integer Upscale"| P5["Display Composite"]
        P5 --> P6["Dual-Kawase Emissive Bloom + Crisp HUD/UI"]
    end
```
* **قاعدة `Zero Mixel Pop`:** تمريرة الـ `Impostors` وتمريرة الـ `Instanced OBB Live Ray-March` تُرسمان في **نفس الـ Low-Res `1:1` Art-Pixel Render Target** (`artW = ceil(viewportW / artPixelScale)`، بحيث `1 horizontal voxel = 1 RT pixel`)؛ فتبقى بكسلات الدبابة المائلة مطابقة 100% لبكسلات الدبابة الساكنة بلا قفزة دقة لحظية.
* **عقد `EntityID (R8UI)` (`1 byte/px`، MRT إضافي خفيف في الـ Low-Res FBO):**
  - `0` = أرضية / خلفية.
  - `1..254` = معرّف دوري على مستوى **الوحدة الكاملة** (البدن + البرج + السبطانة لنفس الدبابة يتشاركون نفس `EntityID` ← صفر خط أسود فاصل بين البدن والبرج!).
  - `255` = الوحدة المحددة/المُختارة (لون Outline تحديد أخضر/أصفر).
  - يرسم شيدر الـ `1-DC Outline` حداً بسمك `1 art-px` (`4n/8n`) حيث يختلف `EntityID` عن جار أقرب عمقاً أو عند ملامسة `EntityID > 0` للأرضية `0` — ما يحافظ على خط التلامس السفلي للجنازير عند `Z = 0` ويمنع الخطوط الداخلية على المباني المدرّجة.

---

### البوابة 4: سلسلة التحويلات الحركية (`6-DOF` + `Recoil` + `Sockets`) وآلة التسليم (`Handback`)

#### 4.1 سلسلة تحويلات `6-DOF` ومعادلة الارتداد المصحّحة
تستخدم كل عقدة في شجرة الأجزاء (`Parent → Child`) دوران **Quaternion** $\mathbf{q}_{\text{local}}$ (مشتق من ترتيب صريح وثابت `Intrinsic Z-Y-X: Yaw(Z) → Pitch(Y) → Roll(X)`):
$$\mathbf{q}_{\text{world}}^{(c)} = \mathbf{q}_{\text{world}}^{(p)} \otimes \mathbf{q}_{\text{local}}^{(c)}$$
$$\mathbf{T}_{\text{world}}^{(c)} = \mathbf{T}_{\text{world}}^{(p)} + R(\mathbf{q}_{\text{world}}^{(p)})\,\mathbf{a}_{\text{attach}}^{(c)} + R(\mathbf{q}_{\text{world}}^{(c)})\,\mathbf{r}_{\text{recoil}}^{(c)}$$
* حيث $\mathbf{r}_{\text{recoil}}^{(c)} = R_z(\theta_{\text{aim}})\cdot(0, -\text{offset\_px}, 0)$ في فضاء الجزء `c` المحلي (بما أن `+Y` للأمام في [SpriteStack2D.gd](file:///root/.gemini/antigravity-cli/worktrees/sprite_stack_studio/voxel_engine_development_plan/adapters/godot/SpriteStack2D.gd#L888-L892) و [sprite_stack_runtime.js](file:///root/.gemini/antigravity-cli/worktrees/sprite_stack_studio/voxel_engine_development_plan/runtime/sprite_stack_runtime.js#L1031-L1041))؛ فتتحرك السبطانة أو البرج دائماً على طول محورها ثلاثي الأبعاد الحقيقي مهما بلغ التفاف البرج أو ارتفاع السبطانة.

#### 4.2 آلة حالة الترقية والتسليم (`IMPOSTOR ↔ RAY_MARCH ↔ HANDBACK_SLEW`)
```mermaid
stateDiagram-v2
    [*] --> IMPOSTOR
    IMPOSTOR --> RAY_MARCH : CamTurn OR Pitch/Roll > 0.35° OR Cutaway/Restack OR LRU_Miss
    RAY_MARCH --> HANDBACK_SLEW : CamStop AND Pitch/Roll < 0.15° AND ω < 2°/s for 80ms AND CellReady
    HANDBACK_SLEW --> RAY_MARCH : Re-triggered (CamTurn / Pitch-Roll > 0.35°)
    HANDBACK_SLEW --> IMPOSTOR : t >= 0.15s (Yaw-Slew complete → Hard Swap, 0% Ghosting)
```
1. **ميكانيكا `Yaw-Slew` بلا Ghosting:** لا يُستخدم أي Alpha-Blend بين `Ray-March` و `Impostor`. بدلاً من ذلك، يبقى الجزء خلال الـ `0.15 s` في حالة **`HANDBACK_SLEW` (يُرندر بـ `RAY_MARCH`)** وتنزلق وضعيته عبر `easeOutCubic` من `(trueYaw, truePitch, trueRoll)` إلى `(snappedCellYaw, 0, 0)`، وعند `t = 0.15 s` يتم **تبديل فوري (Hard Swap)** إلى خلية الـ `Impostor` بتطابق بكسل-لبكسل `100%`.
2. **منع الارتعاش (`Hysteresis`):** الدخول لـ `RAY_MARCH` عند `max(|Pitch_w|, |Roll_w|) > 0.35°`، ولا يخرج إلى `HANDBACK_SLEW` إلا عند تحقق `max(|Pitch_w|, |Roll_w|) < 0.15°` **و** سرعة زاوية `max(|ω_p|, |ω_r|) < 2.0°/s` بشكل مستمر لمدة **`80 ms`** — ما يمنع أي ارتعاش مع أنظمة التعليق النابضية المخمّدة (`Damped Spring`).
3. **استثناء الدوران الأفقي الصرف (`Pure-Yaw Exemption`):** الأجزاء التي تدور حول `Z` فقط (المراوح، الرادارات، الأبراج الأفقية على أرض مستوية) **لا تُرقّى إلى `RAY_MARCH` أبداً** طالما `max(|Pitch_w|, |Roll_w|) ≤ 0.35°`، بل تُبدّل فهرس زاويتها ضمن خلايا `48` المخبوزة في `1` Draw Call.

#### 4.3 ترتيب التظليل و `Oklab Palette Lock` (إلزامي في كل الشيدرات)
`1. Unpack 2×RGBA8 (View-Relative Normal)` ← `2. Team Color Swap (Team4)` ← `3. Dynamic Sun (View-Relative) + MaterialLUT Specular + Socket Point Lights (View-Relative) + RG8 Max-Height Shadow (+Z_w·k_throw, gated by 1 - Emissive4)` ← `4. Emissive Additive Boost (Tex0.RGB × Emissive4)` ← `5. Optional Oklab 3D-LUT Lock (exempting Emissive > 0.15 & Team > 0.15)` ← `6. 1-DC EntityID+Depth Outline (Low-Res RT)` ← `7. NEAREST Upscale to Display` ← `8. Dual-Kawase Emissive Bloom + HUD`.

---

#### جدول بوابات التحقق الحسابية (`Verification Gates V1–V8`)

| البوابة | الاختبار الآلي / التجريبي | معيار القبول الرقمي |
| :---: | :--- | :--- |
| **V1** | مقارنة `2-Pass 26-Neighbor L∞` ضد Brute-Force $O(N^2)$ على مجسمات اختبار (`32³`, `64×64×48`) | خطأ أقصى = **`0`** في 100% من الفوكسلات (صفر Overestimation) |
| **V2** | اختبار `Zero-Tunneling` لأعمدة وجدران بسمك `1 voxel` عند `z_scale ∈ {0.5, 1.0, 2.0}` و `Pitch/Roll ∈ [-35°, +35°]` **شاملاً زاوية `Yaw = 45°, Pitch = 45°` القطرية** | **`100%`** نسبة إصابة مطابقة لـ Brute-Force Ray-Box، وصفر دخول قطري لـ `v == 0` |
| **V3** | قياس `Zero-Pop Handback` و `Zero-Mixel Pop` و `0% Atlas Invalidation` أثناء دوران الكاميرا `0°→360°` وتذبذب `Pitch = ±0.20°` | $\Delta\text{RGB} \le 1/255$، $\Delta\text{Depth} \le 0.125$ فوكسل، **`0` Rebakes** عند دوران $\psi_{\text{cam}}$ فقط، وصفر Mode Chatter |
| **V4** | انطباق إسقاط الـ `Sockets` (`muzzle`, `light`) على فوهة سبطانة مرتفعة `+25°` مع التفاف برج `90°` + `Recoil` | خطأ موضعي شاشي **`< 0.5 px`** وارتداد على محور السبطانة ثلاثي الأبعاد |
| **V5** | تطابق `WebGL2 (RG8 Core)` مع `Godot 4.3+ Reversed-Z` على مشهد تداخل (سبطانة + مبنى ارتفاع `Z = 40` + مروحية `Z = 80`) | انزياح ظل المروحية فوق السطح **`≤ 1 art-px`**، **`0` بكسلات Acne** على الجدران (`G = 0`)، وتطابق **`≥ 99.5%`** |
| **V6** | اختبار ضغط `150` وحدة (`~400` جزء من `~20` نوع قطعة فريد) في مشهد RTS عند الاستقرار وأثناء الدوران الحر | **`≤ 15` Draw Calls** عند الاستقرار، **`≤ 35` Draw Calls** أثناء الدوران الحر (`Instanced OBB`)، خبز `≤ 1.5 ms/f`، و **`60 FPS`** |
| **V7** | اختبار `1-DC EntityID + Depth Outline` على دبابة متعددة الأجزاء (`hull+turret+barrel`) ملامسة للأرض (`Z = 0`) ومبنى مدرّج | خط تلامس كامل عند `Z = 0`، **`0` خطوط فاصلة** بين البدن والبرج، و **`0` خطوط داخلية** على درجات المبنى |
| **V8** | قياس زمن فك وتحميل مبنى ضخم `128×128×96` في Godot 4 عبر كتلة `df_zlib` المسبقة (`bit3 = 1`) | زمن التحميل الكلي + بناء `ImageTexture3D` **`< 10 ms`** (صفر تجمّد GDScript) |

---

## القسم 2 — تفكيك واستنباط معمارية محرك *Tiberian Worlds* (1/9 – 9/9)

على عكس الظن الشائع، محرك *Tiberian Worlds* **ليس محرك 2D Sprite-Stacking تقليدياً**؛ بل هو **محرك فوكسل هجين (Hybrid Voxel Engine)** يجمع بين **الخبز التكيّفي المؤجل للإضاءة (`Deferred 2×RGBA8 Impostor Baking`)** وبين **الـ 3D Texture Ray-Marching اللحظي** عند تحرك الكاميرا أو الانعكاسات، مع استخدام **الكتابة الصريحة للعمق (`Per-Pixel Depth`)** لإلغاء خوارزميات الفرز نهائياً.

### تحليل المراحل التسع (مربوطة بالفقرات والوسائط 1–9)

1. **الوحدة كحجم فوكسل متعدد الأجزاء (`1/9` — `assets/grizzly.json`, `pose3d`):**
   - الوحدة شجرة أحجام فوكسل منفصلة؛ الدبابة *Grizzly* تتكون من 3 أحجام: البدن `28×38×17` (`grizzly-hull`)، البرج `22×32×13` (`grizzly-turret`)، والسبطانة (`grizzly-gun-0`).
   - المقياس الصارم هو **`1 Voxel = 1 Art Pixel`** بمعدل `32 art px` لكل خلية خريطة (ومربعات أرضية `64 px`)، ما يمنع ظهور الـ `Mixels`.

2. **الترستير العكسي باختيار مستوى التقطيع المهيمن (`2/9` — `engine/raster.ts · drawVolumeInverse · rasterSlicePlane`):**
   - يحسب المحرك مساحة الشاشة المغطاة بفوكسل واحد على كل مستوى (`XY`, `XZ`, `YZ`) ويختار الأكبر تغطية. عند كاميرا اللعبة ($E = 42.8^\circ$، `squash = 0.68`, `lift = 1.00`) يكون المستوى المهيمن **`XZ` (38 شريحة عمودية، بخطوة `0.5` عند الحاجة)**.
   - يستخدم **الإسقاط العكسي (`Inverse Mapping`)**: كل بكسل شاشة يُسقَط عكسياً إلى شبكة الفوكسل لمنع فتح الشقوق عند الدوران.

3. **الرسم من الأمام للخلف وتخطي الهواء والمغطّى (`3/9` — `trackCover · emptyReach`):**
   - تُرسم الشرائح من الأقرب للأبعد (`Front-to-Back`) مع تعقب المقاطع المغطاة (`Runs`) فتقفز الشرائح الخلفية فوقها دون اختبار (`1,345` بكسل مكتوب مقابل **`14,615` بكسل متخطّى كـ Runs**، و`186` فقط لاختبار العمق)، مع حقل مسافة هوائي ثنائي الأبعاد لكل شريحة (`emptyReach`) للقفز فوق الفراغ (`131` قفزة بلا قراءة).

4. **الخبز المؤجّل إلى تكتشرين `2×RGBA8` وصفحات `2048²` (`4/9` — `gpu/bake.ts · gpu/atlas.ts · gpu/bakeCrew.ts`):**
   - تُخبز كل زاوية على **Web Workers** (`max(1, min(6, cores ÷ 4))`) إلى **`2×RGBA8` (`8 bytes/texel`)**: `Albedo + Baked AO` + بتّات `Team/Emissive/Material` + `Normal` + `12-bit Height` مقسوم بين التكتشرين.
   - تُعبّأ في صفحات `2048²` (`32 MB` للصفحة): **`48` زاوية (`7.5°`) للمتحرك**، و **`384` زاوية (`0.9375°`) للمباني**، وتُحسب الإضاءة والفرق حياً على الـ GPU.

5. **الـ Hardware Instancing وكتابة العمق لكل بكسل (`5/9` — `drawArraysInstanced`):**
   - `52` مبنى ووحدة (`131` جزءاً) تُرسم بـ **`1 drawArraysInstanced`** لكل صفحة Atlas، بمجموع **`13` Draw Calls للمشهد كاملاً**، وبكتابة عمق كل بكسل مباشرةً (`depth = pivot + y·cos E + z·sin E`) لإلغاء الفرز الطوبولوجي كلياً.

6. **الدوران الهجين: `3D Ray-March` ثم التسليم للخبز (`6/9` — `gpu/atlas.ts · gpu/solid.ts`):**
   - أثناء دوران الكاميرا الحر يُرندر كل نموذج بـ **3D Texture Ray-Marching** (`12 volumes in 12 draw calls` — سماوي في التلوين التشخيصي) مع 3D Distance Field وتخزين اللون لفوكسلات القشرة فقط، ثم يعود للخلايا المخبوزة خلال **`0.15 s`** (`12 instances in 1 draw call` — كهرماني).

7. **الظلال من فوكسلات القشرة فقط داخل قناع `RG` بدمج `MAX` (`7/9` — `drawVolumeShadows`):**
   - تُسقَط القشرة فقط على طول الشمس في خلية ظل مخبوزة، وتُدمج كلها في قناع واحد `RG` بـ **`MAX Blending`** (`2 Draw Calls` للظلال كلها، وتعتيم الأرض بـ `0.58`).
   - يُظهر الفيديو `7.mp4` بوضوح تفصيلاً جوهرياً: ظلال المبنى والدبابة في القناع **حمراء صافية (`G = 0`)** لتعتيم الأرض فقط بلا تظليل ذاتي، بينما **المروحية الطائرة فقط صفراء (`G > 0`)** تحمل ارتفاعها فتعتّم محطة الطاقة أسفلها.

8. **انعكاس الماء بالـ Ray-March المقلوب (`8/9` — `drawMirrored · water`):**
   - لأن الخلية المخبوزة ترى السقف فقط، ينفّذ المحرك تمريرة مرآة تقوم بـ **Ray-Marching للحجم مقلوباً (`z → -z`)** للوحدات المجاورة للماء (`3 volumes = 3 draw calls`) لإظهار البطن وزلاجات الهبوط الحقيقية بسطوع Fresnel يرتفع من **`≈ 0.55`** (`42.8°`) إلى **`0.84`** عند النظر المسطّح.

9. **الاستبعاد الثنائي وذوبان الأيقونات الاستراتيجية (`9/9` — `queueInstance · strategicQuad`):**
   - استبعاد خارج الشاشة بالكرة المحيطة ثم مستطيل الخلية (`105` من `127` مرسوم و`22` مستبعَد عند `Zoom 2.00`).
   - تحت `Zoom 0.23` تذوب النماذج خلال **`0.32 s`** إلى **`50` أيقونة في `1` Instanced Draw Call** (`4` Draw Calls للمشهد كاملاً).

### المخطط المقارن لتدفق البيانات: *Tiberian Worlds* مقابل *VoxelStack Dual-Mode*

```mermaid
flowchart LR
    subgraph TW["Tiberian Worlds (محرك مرجعي)"]
        TW_V["Voxel Volume (JSON/Bin)"] --> TW_CPU["CPU Web Workers (Inverse XZ Slices)"]
        TW_V --> TW_3D["3D Texture (DF + Skin)"]
        TW_CPU --> TW_ATL["2048² Atlas (2×RGBA8)"]
        TW_ATL --> TW_INST["Instanced Quads + gl_FragDepth"]
        TW_3D --> TW_RM["Per-Volume Ray-March (Turn & Water)"]
        TW_INST --> TW_SH["Deferred Lighting + RG MAX Shadows"]
        TW_RM --> TW_SH
    end

    subgraph VS["VoxelStack Studio v1.0 (Dual-Mode الموحّد)"]
        VS_IN["4-View / .vox / .glb + Z-Slice Touch-Up"] --> VS_CORE["Single Voxel SSOT (.vsvox: RG8/RGBA8 Grid + df_zlib + SkinTable)"]
        VS_CORE --> VS_A["Path A: Classic Z-Stack (Canvas2D + Godot SpriteStack2D)"]
        VS_CORE --> VS_GPU["Single GPU Shader (Strict Single-Axis 3D DDA + L∞)"]
        VS_GPU -->|"View-Rel MRT LRU (Bucketed Slabs, 1.5ms/f) + Offline Snapshot"| VS_ATL["2048² LRU Atlas (0% Turn Invalidation)"]
        VS_GPU -->|"Instanced OBB 6-DOF / Yaw-Slew / Cutaway"| VS_RT["Low-Res 1:1 Art-Pixel FBO (Color + Depth + EntityID R8UI)"]
        VS_ATL -->|"Instanced + Two-Stage Culling"| VS_RT
        VS_RT --> VS_COMP["RG8 Shadow (+Z·k_throw, Asym Overscan) + Socket Lights + Oklab + 1-DC Outline → NEAREST Upscale + Bloom"]
    end
```

---

## القسم 3 — التحليل النقدي: المميزات، العيوب، ومقارنة البُنى الثلاث

### 3.1 مميزات معمارية *Tiberian Worlds*
1. **كسر جدار الـ Draw Calls والـ Overdraw:** تحويل `40–60` شريحة لكل جزء إلى **Quad واحد Instanced** يخفض التكلفة بنحو `30×–50×` ويدعم مئات الوحدات في 13 Draw Call.
2. **القضاء الجذري على أخطاء الفرز (`Zero Sorting Artifacts`):** كتابة `gl_FragDepth` لكل بكسل تحل نهائياً مشاكل السبطانات المتداخلة والمروحيات فوق المباني والدورات الطوبولوجية (`Sorting Cycles`).
3. **إضاءة وفصائل ديناميكية بلا تضخيم للخبز:** فصل `Albedo+AO` عن `Normal` و `Team/Emissive/Material` يجعل خبزة واحدة تعمل نهاراً وليلاً ولأي فصيل.
4. **ظلال فيزيائية حقيقية بلا مضاعفة تعتيم:** دمج `MAX` مع قصر قناة `G` على الطائرات يحقق ظلّاً ثلاثي الأبعاد مقنعاً بلا تظليل ذاتي.
5. **مرونة الكاميرا الحرة والانعكاس الحقيقي:** استدعاء الـ Ray-Marcher فقط عند الدوران أو الماء يعطي جودة 3D كاملة دون دفع تكلفتها في الحالة المستقرة.

### 3.2 العيوب والقيود الهندسية في *Tiberian Worlds* (وكيف تعالجها خطتنا)

| العيب / القيد في *Tiberian Worlds* | السبب الجذري | حلّنا المعماري في **VoxelStack Dual-Mode** |
| :--- | :--- | :--- |
| **1. عجز الخلايا المخبوزة عن حركية `6-DOF` (ميلان منحدر / تعليق / رفع سبطانة)** | الخبز يفترض دوماً دوران `Yaw` فقط عند ارتفاع كاميرا ثابت $E = 42.8^\circ$ | **ترقية لحظية لكل جزء نشط (`Per-Part Promotion`)** مع `Instanced OBB Ray-Marching`، استثناء `Pure-Yaw`، و `Yaw-Slew` مع `Hysteresis (80 ms)` |
| **2. ازدواجية الـ Rasterizer وخطر `1px Pop` أو `Mixel Pop`** | خبز الـ Impostor بـ CPU `drawVolumeInverse` مقابل Ray-March على GPU | **مصدر شيدر GPU واحد (`Strict Single-Axis 3D DDA + L∞`)** داخل **`Low-Res 1:1 Art-Pixel FBO`** يضمن تطابق `Bit-Exact` و `Zero Mixel Pop` |
| **3. ارتفاع Draw Calls أثناء دوران الكاميرا (`1` Draw Call لكل حجم)** | رسم كل حجم Ray-March منفصلاً (`12 volumes = 12 draw calls`) | **`Instanced OBB Ray-Marching` حسب نوع القطعة** (`1 drawArraysInstanced` لكل نوع فريد ← `≤ 35 Draw Calls` لـ 150 وحدة حتى أثناء الدوران) |
| **4. إبطال وتجزؤ صفحات `2048²` (`32 MB/page`) عند دوران الكاميرا** | ربط Normal بفضاء العالم وتعبئة خلايا متغيرة الأحجام | **`View-Relative OctNormal`** (`0%` إبطال عند دوران الكاميرا) + **`Bucketed Fixed-Tile Slabs`** (`O(1)`، `0%` تجزؤ) + `Two-Stage Frustum Culling` |
| **5. غياب مسار خفيف لـ 2D الخالص وتأثيرات البناء التراكمي (`Re-stack`)** | الاعتماد الكامل على WebGL2 المتقدم والـ Impostors | الإبقاء على **Path A (`Classic Z-Stack`)** + دعم `Z-Cutaway / Re-stack` في Path B عبر `interior_rgb` ووسم الداخل `0` |
| **6. صعوبة النقل المباشر إلى Godot 4 (`GL_MAX`, `EXT_float_blend`, بطء `GDScript DF`)** | اعتماد ضمني على OpenGL Z-range و Web Workers | **عقد محايد:** `12-bit Local Z`، `RG8 UNORM`، **`df_zlib`** اختياري (`< 5 ms` بـ C++ zlib)، و**Hardware Z-Buffer Ortho** للظلال في Godot 4 |
| **7. قيد البيانات في انعكاس الماء لأصول `4-View`** | أوراق `TOP\|SIDE\|FRONT\|BACK` لا تحتوي منظوراً سفلياً حقيقياً | تأجيل تمريرة انعكاس الماء كـ **Optional Pass (Phase 4)** مع وسم `has_true_underside` لأصول `.vox`/`.glb` |

### 3.3 مصفوفة المقارنة الشاملة

| المعيار | `VoxelStack v0.01` (Classic Z-Stack) | *Tiberian Worlds* | **VoxelStack v1.0 (`Dual-Mode`)** |
| :--- | :---: | :---: | :---: |
| **مصدر الأصول (4-View / `.vox` / `.glb` / Z-Edit)** | ✅ متفوق جداً | ❌ فوكسل جاهز فقط | ✅ **كامل + مصنّف `Material ID` + `interior_rgb`** |
| **الأداء لـ 150 وحدة RTS (استقرار / دوران حر)** | ⚠️ عالية (40+ شريحة/جزء) | ✅ `~13` / ⚠️ `1/حجم` | ✅ **`≤ 15` (استقرار) / `≤ 35` (دوران حر `OBB Instancing`)** |
| **تداخل السبطانات والطائرات (`Depth`)** | ⚠️ فرز 2D (`sortRenderables`) | ✅ `gl_FragDepth` لكل بكسل | ✅ **`gl_FragDepth` / Reversed-Z `DEPTH`** |
| **فيزياء `6-DOF` + ارتداد 3D حقيقي** | ❌ إطارات X/Y محدودة | ❌ دوران كاميرا فقط | ✅ **ترقية فورية + `R(q_c)` recoil + `Hysteresis`** |
| **ثبات الـ `LRU Atlas` عند دوران الكاميرا** | لا ينطبق | ⚠️ يعتمد على زوايا العالم | ✅ **`0% Invalidation` (`View-Relative`) + `Bucketed Slabs`** |
| **تطابق البكسل (`Zero-Pop` / `Zero-Mixel Pop`)** | لا ينطبق | ⚠️ CPU Baker vs GPU RM | ✅ **`Bit-Exact` + `Low-Res 1:1 Art-Pixel FBO`** |
| **الظلال الموحدة + ظل الطائرات فوق المباني** | ⚠️ لكل وحدة فقط (`CanvasGroup`) | ✅ قناع `RG MAX` موحّد | ✅ **`RG8 Core` + `+Z_w·k_throw` + `Asymmetric Overscan`** |
| **الـ `Outline` عند تلامس الأرض + `Oklab Lock`** | ⚠️ Offscreen لكل وحدة | ❌ بلا `Oklab Palette Lock` | ✅ **`1-DC EntityID+Depth Outline` + `Oklab 3D-LUT`** |
| **توافق Godot 4 الأصيل وسرعة التحميل** | ✅ `SpriteStack2D` (2D) | ❌ ويب مخصص فقط | ✅ **`SpriteStack2D` (A) + `VoxelWorldBatch3D` + `df_zlib < 5 ms` (B)** |

---

## القسم 4 — خطة التطوير المرحلية الشاملة (`Roadmap`)

### المرحلة 0 — العقد الثنائي، نواة `.vsvox`، وتصنيف المواد (مقسّمة إلى `0A` و `0B`)
**الهدف:** إيقاف «رمي» الـ `VoxelVolume` بعد الخبز، وإنتاج ملف `.vsvox` مضغوط ومتطابق مع بوابات التحقق (**V1, V2, V8**) مع الحفاظ على توافق `100%` مع `metadata.json v2.0`.

#### المرحلة `0A` — النواة المعزولة والاختبارات الآلية (`engine/` + `tests/` — بلا تعديل على خط الاستوديو بعد)
1. **وحدة حقل المسافة والقشرة (`engine/distance_field.py` — جديد):**
   - استخراج فوكسلات القشرة (6-connected air neighbors) وحساب `interior_rgb` (متوسط ألوان القشرة مُعتّماً `0.55×`).
   - تنفيذ `compute_chebyshev_df_3d(occ)` بخوارزمية **`2-Pass Exact 26-Neighbor Sweep`** وبناء `Grid3D` (`RG8` افتراضياً، `RGBA8` تلقائياً عند `skin_count > 65,279`) مع ضغط `df_zlib` اختياري.
   - توفير مرجع **`strict_single_axis_dda_cpu(...)`** في NumPy (شاملاً قفزة `L∞` الصحيحة بلا `ε`) لاختبار البوابة **V2** (بما في ذلك اختبار الجدران القطرية عند `Yaw = 45°, Pitch = 45°`) وللتصدير Offline بدون GPU في `cli.py`.
2. **وحدة المواد والـ Octahedral Encoding (`engine/materials.py` — جديد):**
   - مصنّف تلقائي مبدئي لـ `4-bit Material ID` (`16-entry MaterialLUT`: درع مطفي، معدن، زجاج، مطاط، طاقة...) + دوال `encode_octahedral_u8` / `decode_octahedral_u8` بدقة `< 0.5°`.
3. **المُرمِّز الثنائي `.vsvox` (`engine/vsvox.py` — جديد):**
   - كتابة وقراءة حاوية `VSVX v1` كاملةً (`flags` شاملةً `bit3: has_precomputed_df` و `bit4: has_true_underside`، `interior_rgb`، `caster_layer_default`، `occ_bitmask_rle_zlib`، `df_zlib` الاختياري، و `SkinTable 2×RGBA8`).
4. **اختبارات المرحلة `0A` (`tests/test_vsvox_contract.py` — جديد):**
   - اجتياز البوابتين **V1** (مطابقة `L∞ DF` ضد Brute-Force بصفر خطأ) و **V2** (`Zero-Tunneling` عند `z_scale ∈ {0.5, 1.0, 2.0}` والزاوية القطرية `45°`)، بالإضافة لاختبار Round-Trip لحاوية `.vsvox`، ودقة Octahedral Normal، وحجم وزمن فك `df_zlib` لمجسم `128×128×96`.

#### المرحلة `0B` — الربط بالاستوديو والـ API والـ CLI (إضافياً بلا كسر لـ `v2.0`)
1. تحديث [maps.py](file:///root/.gemini/antigravity-cli/worktrees/sprite_stack_studio/voxel_engine_development_plan/engine/maps.py#L64-L98): تمرير `canonical_dz` إلى `compute_sdf_normals` لإنتاج متجهات وحدة فيزيائية حقيقية، وإضافة قناع فرشاة `material` في [project.py](file:///root/.gemini/antigravity-cli/worktrees/sprite_stack_studio/voxel_engine_development_plan/engine/project.py#L46-L56).
2. تحديث [types.py](file:///root/.gemini/antigravity-cli/worktrees/sprite_stack_studio/voxel_engine_development_plan/engine/types.py)، [exporter.py](file:///root/.gemini/antigravity-cli/worktrees/sprite_stack_studio/voxel_engine_development_plan/engine/exporter.py)، و [pipeline.py](file:///root/.gemini/antigravity-cli/worktrees/sprite_stack_studio/voxel_engine_development_plan/engine/pipeline.py): ترقية `metadata.json` إلى `schema_version = "3.0"` بحقل `"vsvox"` إضافي لا يكسر قارئات `v2.0`.
3. تحديث [server.py](file:///root/.gemini/antigravity-cli/worktrees/sprite_stack_studio/voxel_engine_development_plan/server.py#L2334-L2595) لتخديم `.vsvox` الحي (مع LRU Cache مرتبط بـ `build_token`) وتحديث [cli.py](file:///root/.gemini/antigravity-cli/worktrees/sprite_stack_studio/voxel_engine_development_plan/cli.py) لدعم `--format dual|stack|vsvox` و `--precompute-df auto|on|off`.

---

### المرحلة 1 — مشغّل WebGL2 المرجعي: `3D DDA`، `LRU Impostor Baker`، و `Instanced OBB` (`runtime/`)
**الهدف:** بناء النواة التشغيلية المرجعية لـ `Path B` بـ WebGL2 خالٍ من الاعتماديات (Zero-Dependency ES6)، وتحقيق البوابات **V3, V4, V6**.

1. **محمّل `.vsvox` وباني `Grid3D` (`runtime/vsvox_loader.js` — جديد):**
   - فك ضغط `.vsvox` بـ `DecompressionStream("deflate")`، قراءة `df_zlib` مباشرة عند `bit3 == 1` أو تشغيل `2-Pass 26-Neighbor Sweep` في `< 2 ms`، ورفع `Grid3D` (`gl.RG8` / `gl.RGBA8` كـ `TEXTURE_3D` بفلتر `NEAREST`) و `SkinTable` (`2×RGBA8` `TEXTURE_2D`).
2. **شيدر الـ Ray-Marcher الموحّد (`runtime/shaders/voxel_dda.glsl` — جديد):**
   - تنفيذ `Index-Space Transform` + قفزة `L∞` الصحيحة + `Strict Single-Axis 3D DDA` مع دعم 3 أوضاع عبر الثوابت/Uniforms:
     1. **وضع الخبز (`MRT View-Relative Impostor Bake`):** يكتب `Tex0 (RGB+H_lo)` و `Tex1 (ViewRelOctNormal+Team4+Em4+Mat4+H_hi)` داخل بلاطة في صفحة `2048²`.
     2. **وضع خبز الظل (`Shadow Bake`):** يطلق أشعة موازية لـ `-L_sun` على القشرة ويكتب `RG8` (`R = 1` تغطية، `G = 0` للأرضي أو ارتفاع نسبي للمرتفع).
     3. **وضع الرندر الحي (`Instanced OBB Live 6-DOF / Yaw-Slew / Cutaway`):** يرندر داخل **`Low-Res 1:1 Art-Pixel FBO`** بـ **`1 drawArraysInstanced` لكل نوع قطعة فريد**، مع كتابة `gl_FragDepth` و `EntityID (R8UI)` وتظليل `v == 0` بـ `interior_rgb` عند `Z-Cutaway / Re-stack`.
3. **مدير صفحات `2048² LRU Atlas` بمخصّص `Bucketed Fixed-Tile Slabs` (`runtime/voxel_atlas_lru.js` — جديد):**
   - تقسيم كل صفحة `2048²` إلى **`16` Super-Block بحجم `512×512`**؛ كل Super-Block مخصّص لرتبة بلاطة ثابتة واحدة (`64 / 96 / 128 / 192 / 256` شاملةً `1px` gutter) ← تخصيص وإخلاء بـ **`O(1)` و `0% Fragmentation`**.
   - **مفتاح الفهرسة في `View-Relative Space`:** `(assetId, partId, quantize(θ_rel, N_facings), quantize(E_cam, 0.5°))` ← **`0%` إبطال عند دوران الكاميرا**.
   - **استبعاد إلزامي ثنائي المرحلة في `queueInstance()`:** `Bounding Sphere` ← `Screen Cell AABB` قبل طلب أي بلاطة (حماية ضد `Atlas Thrashing`)، وتكميم الزوايا (`48` للمتحرك، `384` للمباني، أو تكيّفي $N = \operatorname{clamp}(\lceil 2\pi R_{\text{px}} / 1.5\rceil, 32, 384)$)، وميزانية خبز صارمة `≤ 1.5 ms` (`4–8` خلايا/إطار) مع fallback لحظي لـ `Live Ray-March` عند الـ Cold-Start.
4. **مجمّع الـ Instancing وحركية 6-DOF (`runtime/voxel_gl_runtime.js` — جديد):**
   - شجرة تحويلات `Quaternion (Yaw → Pitch → Roll) + R(q_world^(c)) Recoil + 3D Sockets` متطابقة مع البوابة 4.1.
   - آلة حالة `IMPOSTOR ↔ RAY_MARCH ↔ HANDBACK_SLEW` بـ `Hysteresis (0.35°/0.15° + 80 ms)` و `Yaw-Slew (0.15s → Hard Swap)` واستثناء `Pure-Yaw`.
   - رسم كل الأجزاء المستقرة بـ **`1 drawArraysInstanced` لكل صفحة Atlas** + كل الأجزاء النشطة بـ **`1 drawArraysInstanced` لكل نوع قطعة OBB** داخل `Low-Res 1:1 Art-Pixel FBO`.

---

### المرحلة 2 — الظلال ثلاثية الأبعاد، الإضاءة المؤجلة، والـ `Outline`، وتطوير استوديو `Path B` (`runtime/` + `frontend/`)
**الهدف:** تفعيل كامل القوة البصرية للـ `2×RGBA8` وتحقيق البوابات **V5, V7** وترقية الاستوديو إلى مختبر `WYSIWYG` متكامل.

1. **تمريرة الظلال ثلاثية الأبعاد (`RG8 Core + gl.MAX` مع `Asymmetric Overscan`):**
   - توسيع حدود `Frustum Culling` لتمريرة الظل باتجاه الشمس ($-\mathbf{k}_{\text{throw}}$) بمقدار $Z_{\text{air,max}}|\mathbf{k}_{\text{throw}}|$.
   - إنشاء FBO قناع الظل بـ **Asymmetric Overscan** على الجانب الفعّال فقط حسب **`Z_struct_max`** (بشمول حدّ `+ cos E`).
   - استخدام **`RG8` (`WebGL2 Core`)** افتراضياً مع `Z_shadow_max = 256.0` ثابت (`G = 0` للأرضي، `G = altitude` للمرتفع)، وحصر الترقية لـ `RG16F` بشرط تحقق **`EXT_color_buffer_float && EXT_float_blend`** معاً وعند الحاجة (`Z_shadow_max > 256`).
2. **شيدر الإضاءة الموحّد والتمريرات اللاحقة (`runtime/shaders/voxel_impostor.glsl` و `voxel_post.glsl`):**
   - تدوير $\mathbf{L}_{\text{sun}}$ ومواضع `≤ 32` ضوء `Socket` إلى `View-Relative Space` مرة واحدة/إطار على الـ CPU.
   - حساب الإضاءة عبر `View-Relative OctNormal` + `16-entry MaterialLUT` + `Team4` + قراءة قناع الظل بإسقاط $(X_w, Y_w) + Z_w\cdot\mathbf{k}_{\text{throw}}$ + `Emissive4` + `Oklab 3D-LUT` الاختياري داخل `Low-Res 1:1 RT`.
   - **`1-DC EntityID + Depth Outline`:** تمريرة شاشة واحدة داخل الـ `Low-Res 1:1 RT` تقرأ `EntityID (R8UI)` + `Depth` لرسم حدّ `4n/8n` نظيف عند تلامس الأرض (`Z = 0`) وبين الوحدات المختلفة بلا خطوط داخلية.
   - **التركيب النهائي:** تكبير `NEAREST` (أو Sharp Pixel Upscale) إلى شاشة العرض الأصلية، ثم تمريرة **`Dual-Kawase Emissive Bloom`** وواجهات HUD.
3. **ترقية الاستوديو (`frontend/viewer3d_gl.js`, `viewer3d.js`, `editor4view.js`, `material_module.js`, `app.js`):**
   - مفتاح تبديل فوري: **`Path A (Canvas2D Stack)` ↔ `Path B (WebGL2 Hybrid)`**.
   - **مختبر `6-DOF` حي:** منزلقات ميلان منحدر (`Slope Pitch/Roll`)، محاكاة تعليق نابضي مخمّد (`Damped Spring` لاختبار الـ Hysteresis)، ورفع سبطانة مع ارتداد ثلاثي الأبعاد حقيقي.
   - **لوحة تشخيص مستلهمة من *Tiberian Worlds*:** تلوين تشخيصي (`Cyan` = Ray-March، `Yellow` = Handback Slew، `Amber` = Impostor + شريط `Ease`)، عداد Draw Calls حي (استقرار ودوران)، عداد `Atlas Invalidation`، Heatmap لـ `Bucketed LRU Slabs`، ومُعاين لقناع الظلال `RG` و `EntityID` و `Depth`.
   - **أداة `Material ID`:** تبويب قناع خامس خفيف في `editor4view.js` + زر تصدير **`Offline Snapshot`** (`2×RGBA8 PNG/KTX2`).
4. **ترقية `runtime/runtime_demo.html`:** مشهد `Path B Showcase` يضم `150` وحدة (`~400` جزء)، مروحية تطير فوق مصنع بارتفاع `Z = 40` وتسقط ظلّها الدقيق على سطحه (`+ Z_w·k_throw`)، دبابات على منحدرات بسبطانات مرتفعة وأضواء فوهات ليلية.

---

### المرحلة 3 — محوّل Godot 4.2+ لمسار الجيل الجديد (`adapters/godot/`)
**الهدف:** نقل العقد المختبر رياضياً إلى Godot 4 Spatial Ortho دون المساس بمحول `SpriteStack2D.gd` الحالي (Path A)، واجتياز البوابتين **V5 و V8**.

1. **فصل نظيف بين المسارين في `adapters/godot/`:**
   - يبقى [SpriteStack2D.gd](file:///root/.gemini/antigravity-cli/worktrees/sprite_stack_studio/voxel_engine_development_plan/adapters/godot/SpriteStack2D.gd) و [sprite_stack.gdshader](file:///root/.gemini/antigravity-cli/worktrees/sprite_stack_studio/voxel_engine_development_plan/adapters/godot/sprite_stack.gdshader) كما هما لمشاريع `Node2D` الخفيفة (`Path A`).
   - إضافة وحدة `Path B` في `adapters/godot/voxel_path_b/`:
     - `VsvoxLoader.gd`: قراءة `.vsvox` وفك **`df_zlib`** عبر C++ `PackedByteArray.decompress()` في **`< 5 ms`** (اجتياز **V8** بلا `GDExtension`!) وبناء `ImageTexture3D` (`Image.FORMAT_RG8` / `FORMAT_RGBA8`) + `SkinTable`.
     - `VoxelWorldBatch3D.gd`: تشغيل `Low-Res 1:1 SubViewport` (تطابق `Zero Mixel Pop`)، إدارة `MultiMeshInstance3D` لكل من **Instanced Impostors** و **Instanced OBB Ray-Marching**، `Two-Stage Frustum Culling`، و `Hysteresis / Yaw-Slew`، مع قناع ظلال أرضي + `SubViewport` أورثوغرافي للمُسقِطات المرتفعة يكتب ارتفاعها في **Hardware Z-Buffer (24-bit)** و `Asymmetric Overscan`.
     - `voxel_impostor.gdshader` + `voxel_raymarch.gdshader` (`shader_type spatial; render_mode unshaded, depth_draw_always;`): تنفيذ نفس فك ترميز `2×RGBA8` و `Strict Single-Axis 3D DDA` وتحويل `(x, y, z)_vsvox → (x, z, y)_godot` وكشف تلقائي لـ **Reversed-Z (`u_reversed_z`)** عبر `RenderingServer.get_current_rendering_method()`.
2. **اختبار التطابق البصري (V5 و V8):** مقارنة إطار بإطار بين WebGL2 وGodot 4.3+ على نفس `.vsvox` ومشهد المروحية فوق المصنع وقياس زمن تحميل `128×128×96`.

---

### المرحلة 4 — وحدات اختيارية مؤجلة (`Optional Passes` — خارج النواة الأساسية لـ v1.0)
تُبنى هذه الوحدات لاحقاً **دون تعديل بايت واحد في عقد `.vsvox` أو الشيدرات الأساسية**:

- **الوحدة 4A — ذوبان الأيقونات الاستراتيجية (`Strategic Zoom Icon Melt`):** استثمار الـ Hook الخفيف `lodFactor` الموجود في `VoxelWorldBatch` لإضافة `0.32 s` Melt نحو دلو `1 Instanced Draw Call` للأيقونات التكتيكية تحت عتبة زوم مخصصة (مثلاً `zoom < 0.23`).
- **الوحدة 4B — انعكاس باطن المجسم على الماء (`z → -z` Mirror Pass + Fresnel):** تمريرة اختيارية تقبل Stencil/Mask لسطح الماء من اللعبة المضيفة وتستدعي `voxel_dda.glsl` مقلوباً (`z → -z`) للأصول ذات العلامة `has_true_underside == 1` (`.vox` / `.glb`)، مع معامل Fresnel (`0.55` عند `42.8°` إلى `0.84` مسطحاً)، ولاحقاً خيار طلاء سفلي لأوراق `4-View`.

### الاستبعادات الصريحة (`Explicit Exclusions`)
للحفاظ على بساطة خالية من الفقد وأقل سطح أخطاء ممكن، **تُستبعد صراحةً** من نطاق `VoxelStack Studio`:
- محرك تضاريس كامل / محرر خرائط / محاكاة موجات مياه كاملة.
- منطق RTS (Pathfinding، Fog-of-War، AI، الشبكة، إدارة الموارد).
- محرك فيزياء أجسام صلبة كامل (نستقبل وضعية `6-DOF (pos, quat)` جاهزة من اللعبة المضيفة، ونوفر أداة محاكاة ميلان وتعليق في الاستوديو للاختبار فقط).

---

## القسم 5 — خريطة الملفات وسجل المخاطر الهندسية

### 5.1 خريطة التعديلات والملفات الجديدة

| المجلد | ملفات جديدة | ملفات قائمة تُحدّث (إضافياً بلا كسر) |
| :--- | :--- | :--- |
| **`engine/` (`0A` ثم `0B`)** | `distance_field.py`، `materials.py`، `vsvox.py` (`0A`) | `types.py`، `maps.py` (`canonical_dz` normals)، `project.py` (قناع `material`)، `exporter.py` (`metadata v3.0` + `.vsvox`)، `pipeline.py` (`0B`) |
| **`root` (`0B`)** | — | `server.py` (endpoint `.vsvox` + LRU preview cache)، `cli.py` (`--format dual\|stack\|vsvox` + `--precompute-df`) |
| **`runtime/` (1–2)** | `vsvox_loader.js`، `voxel_atlas_lru.js` (`Bucketed Slabs`)، `voxel_gl_runtime.js` (`OBB Instancing`)، `shaders/voxel_dda.glsl`، `shaders/voxel_impostor.glsl`، `shaders/voxel_post.glsl` | `sprite_stack_runtime.js` (تصدير مساعدات `Quaternion/6-DOF` المشتركة مع Path A)، `runtime_demo.html` (`Path B Showcase`) |
| **`frontend/` (2)** | `viewer3d_gl.js` (مُحرك معاينة Path B WebGL2 + `Low-Res 1:1 RT`)، `material_module.js` | `viewer3d.js` (تبديل `Path A ↔ Path B`)، `editor4view.js` (قناع `Material ID`)، `app.js`، `index.html`، `i18n.js` |
| **`adapters/godot/` (3)** | `voxel_path_b/VsvoxLoader.gd` (`df_zlib`)، `voxel_path_b/VoxelWorldBatch3D.gd` (`MultiMesh` OBB+Impostor)، `voxel_path_b/voxel_impostor.gdshader`، `voxel_path_b/voxel_raymarch.gdshader` | `README_GODOT4.md` (توثيق المسارين A و B) |
| **`tests/` (`0A`, 1)** | `test_vsvox_contract.py` (`V1, V2, V8`)، `test_runtime_gl_math.mjs` (`V3, V4`) | الحفاظ على `test_slice_patch_v31a.py` ناجحاً 100% |

### 5.2 سجل المخاطر الهندسية والتخفيف

| الخطر | الأثر | آلية التخفيف المدمجة في العقد |
| :--- | :---: | :--- |
| **تعطيل `Early-Z` بسبب كتابة `gl_FragDepth`** | انخفاض Fillrate عند كثافة عالية على الموبايل | الرسم داخل `Low-Res 1:1 Art-Pixel FBO` (عدد بكسلات أقل بـ `4×–16×`) + `Tight Screen Bounds` + `Two-Stage Frustum Culling` |
| **انزياح ظل الطائرات فوق المباني و `Self-Shadowing Acne`** | أخطاء ظل بصرية قبيحة على الجدران والأسطح | إسقاط `+ Z_w·k_throw` مع `+ Z_w·cos E` و `Asymmetric Overscan` + قصر `G > 0` على المُسقِطات المرتفعة (`G = 0` للأرضية) + `Z_shadow_max` ثابت |
| **كسر `gl.MAX` على `RG16F` بغياب `EXT_float_blend`** | خطأ `GL_INVALID_OPERATION` واختفاء الظلال على الموبايل/Safari | اعتماد **`RG8` (`WebGL2 Core 100%`)** افتراضياً، واشتراط تحقق **`EXT_color_buffer_float && EXT_float_blend`** معاً قبل أي ترقية اختيارية لـ `RG16F` |
| **ثغرة `Diagonal Teleport` عند `Yaw=45°, Pitch=45°`** | اختراق جدران `1 voxel` أو دخول غير شرعي لـ `v == 0` | إلزام **`Strict Single-Axis 3D DDA`** + قفزة `L∞` صحيحة عبر تحديث `bFar[winAxis]` بلا `ε` عائمة + اختبار آلي في البوابة **V2** |
| **تجمّد `3–6 s` عند بناء `L∞ DF` بـ GDScript في Godot 4** | تجميد الإطارات عند تحميل مباني `128³` | علم **`bit3: has_precomputed_df`** وتخزين `df_zlib` لتفكّه Godot 4 بـ `C++ zlib` في **`< 5 ms`** (البوابة **V8**) |
| **`Mixel Pop` و `Mode Chatter` وانهيار Draw Calls أثناء الدوران** | وميض بصري وتذبذب شيدر وهبوط FPS | `Low-Res 1:1 Art-Pixel RT` + `Hysteresis (0.35°/0.15° + 80 ms)` + `Yaw-Slew` (صفر Alpha-Blend) + **`Instanced OBB Ray-Marching`** (`≤ 35 Draw Calls`) |
| **إبطال أو تجزؤ `2048² LRU Atlas` عند دوران الكاميرا** | وميض وهدر VRAM | **`View-Relative OctNormal`** (`0%` إبطال) + **`Bucketed Fixed-Tile Slabs`** (`16 × 512²` Super-Blocks، `0%` تجزؤ، $O(1)$) + `Two-Stage Culling` |
| **تفاوت `Reversed-Z` بين محركات الرندر في Godot 4** | انقلاب العمق بين Forward+ و Compatibility | كشف `RenderingServer.get_current_rendering_method()` تلقائياً وتمرير `u_reversed_z` للشيدرات |
| **أخطاء تقريب `UNORM8` عند فك `RG8` / `H12`** | فهرس `SkinTable` تالف أو بكسل خاطئ | `int(round(val * 255.0))` الصارم + فلتر `NEAREST` بلا Mipmaps على `Grid3D` و `SkinTable` و `Atlas` |
| **باطن غير دقيق لأصول `4-View` في انعكاس الماء مستقبلاً** | عيوب مرئية في المرحلة 4 الاختيارية | وسم `bit4: has_true_underside` في رأس `.vsvox` (`1` لـ `.vox`/`.glb` و `0` لـ `4-View`) وإبقاء الانعكاس اختيارياً في Phase 4 |
