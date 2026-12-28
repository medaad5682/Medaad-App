# ملاحظات تنفيذ خطة الحماية (الفحوصات البنيوية)

> ⚠️ الباتش ده **اتكتب من غير ما يتبني أو يتشغّل** (مفيش MSVC/Dart هنا). ابنيه في الـ CI
> وجرّبه على جهاز تجريبي قبل أي حاجة.

## اللي اتنفّذ

| المرحلة | الحالة |
|---|---|
| ٠ تشخيص | ✅ إصلاح فتح الـ thread (THREAD_QUERY_INFORMATION) + عدّادات `ftDiag=[...]` + build id + علامة `BLIND:` لو الفحص ما قدرش يفحص أي thread. ❌ لسه: تظبيط سكربت `frida_footprint.py` (مقارنة B مقابل baseline B وفلترة اللوج بالتوقيت). |
| ١ بنيوي | ✅ MEM_MAPPED/PRIVATE تنفيذي بالـ KB، PE في ذاكرة غير image، hooks على كل exports في 5 DLLs، `.text` مقابل القرص. ❌ لسه: تأكيد الـ foreign thread بفحص الـ stack. |
| ٢ تجميع | ✅ فئات memory / threads / code_mod / env، فئتين = حجب لاصق (`instrumentation_confirmed`)، فئة واحدة = تسجيل وتقرير، وسطر dry-run `WOULD BLOCK`. |
| ٣ مؤيّدات | ✅ `debugger(flags)` والأب غير المسموح بقوا مؤيّدين بس (ثوابت في `security_policy.dart` تقدر ترجّعها)، أسماء threads/pipes مؤيّد، `HARDEN_DYNAMIC_CODE` تجربة افتراضي 0. |
| ٤ حماية الفاحص | ✅ thread مراقبة بتوقيت عشوائي + لقطة من thread الفحص الدوري، `.text` الـ exe بيغطّي كود الفاحص نفسه، نبض واقف/مش شغّال = `structural_watchdog` (fail-closed لما تفعّله). |
| ٥ السيرفر | ❌ مش في الريبو ده. |

## الفحوصات البنيوية مفعّلة افتراضيًا
`structural_memory` و`export_hooks` و`text_integrity` و`structural_names` و`structural_watchdog` الافتراضي بتاعها (مفعّل ✓ + تقارير ✓) في `security_config.dart`.
1. الـ ids دي لازم تتضاف في `windowsSecurityConfigHelper.js` في الباك إند بنفس الأسماء **وبنفس الافتراضي (true)**، وإلا قيمة الباك إند هي اللي بتكسب.
2. الـ baseline اتقاس على جهاز واحد (Hyper-V بدون AV). راجع أحداث `would_block` / `structural_memory` / `export_hooks_info` / `text_mismatch` على أجهزة فيها antivirus وقارئات شاشة وRDP، وأي فحص يطلّع false positive حوّله «مراقبة فقط» من اللوحة.
3. فئة واحدة لوحدها = تسجيل وتقرير. فئتين مختلفتين في نفس الفحص = حجب لاصق. الاستثناء: `structural_watchdog` بيحجب لوحده لو المراقب وقف (وبيتجاهل الفجوات الطويلة بين الفحوصات عشان السكون/الـhibernate).
4. في تجربة الفوتبرنت القديمة السيرفر كان مقفّل `debugger` و`code_injection` و`parent_process`. أعد التجربة بيهم مفعّلين.

## إشارة الـ threads
- thread **عنوان بدايته المسجّل** في MEM_PRIVATE ومؤكَّد = حجب قوي لاصق لوحده (`SecurityPolicy.privateStartThreadStandaloneBlock`، ترجّعه `false` لو ظهر false positive).
- **latch في native:** thread المراقبة بيدوّر على thread بدايته private كل ~1–3.5 ثانية (أسرع من الفحص الدوري 4–7 ثواني). لو اتشاف في فحصين، أو الـ thread خلص والكود لسه موجود (MEM_COMMIT + PRIVATE + تنفيذي) = مؤكَّد ومتقفل لحد نهاية العملية، وبيوصل لـ Dart بـ `foreignThreadLatched` فيتأكد فورًا من غير ما يستنى فحصين تانيين. لو الذاكرة اتحرّرت = race عابر وبيتشال.
- عيّنة RIP الحيّة (`liveRipEnforced = true`) بتفضل إشارة ضعيفة: بتتعدّ أو بتتدمج مع فئة تانية، وعمرها ما بتحجب لوحدها.
- `foreign_thread_blind` في التقارير = الفحص ما قدرش يفحص أي thread (`ftDiag=[BLIND:...]` أو `early:...`).
- في اللوج: `foreignThread=thread:<hex>:private (latched)` و`ftDiag=[... latch=<hex>:private]` لما الـ latch يتفعّل.

## تسريع الحجب + إشارات الـ threads الإضافية (تعديل ديسمبر)
1. **حجب الـ thread المنفرد فوري:** في `_evaluateCore` شرط `immediateNow` بقى يشمل أي اكتشاف قوي detail بتاعه بيبدأ بـ `private_start_thread` (المسار المنفرد). المسار المدعوم بإشارة تانية detail بتاعه بيبدأ بـ `thread:` فمش متأثر. بدل التأخير العشوائي 3–15 ثانية بقى الحجب في نفس الفحص اللي اكتشفه. مفتاح الإيقاف: `foreign_thread` من اللوحة أو `privateStartThreadStandaloneBlock = false`.
2. **لقطة handles فورية عند تثبيت الـ thread:** `DoPollForeignThreadLatch` بتصفّر `g_hh_next_tick` أول ما latch (private أو mapped) يتثبّت، فاللقطة التانية (اللي بتأكّد الحامل) بتتاخد في أول دورة للمراقب بدل ~15 ثانية. (اتنقل تعريف `g_hh_mu`/`g_hh_next_tick` فوق الـ latch، والتصفير بيتم بعد فك `g_ftl_mu` عشان مفيش قفلين متداخلين.)
3. **latch للـ threads في MEM_MAPPED تنفيذية:** `FindPrivateStartThread` بتدوّر كمان على thread بدايته MEM_MAPPED + تنفيذي (نفس لقطة الـ threads، من غير لقطة زيادة). ليها latch منفصل (`g_ftl_m_*`) وحقل مستقل `mappedLatchedThread` لـ Dart، فمبترثش الحجب المنفرد. **مفعّل افتراضيًا** (`SecurityPolicy.mappedLatchedThreadEnforced = true`) كمؤيّد في فئة threads: مش بيحجب لوحده، لازم فئة مستقلة تانية معاه. لو ظهر false positive على أجهزة فيها WARP وAV/overlay حوّله `false` (يرجع مراقبة فقط: dry-run `WOULD BLOCK (report-only)` + `event=mapped_latched_thread (enforced=false)`) أو حوّل مفتاح `foreign_thread` «مراقبة فقط» من اللوحة.
4. **بصمة مجموعة DLLs (مؤيّد ضعيف):** `DllNotifyCallback` بيسجّل أول تحميل لـ lz32/cabinet/wininet/winhttp، ولو 3 منهم خلال ثانية بيتقفل `dllGroupHit`. في Dart بتدخل فئة `env` (`SecurityPolicy.dllGroupCorroborates`) ومش بتحجب لوحدها أبدًا. بتتبلّغ `event=dll_group`. ⚠️ بصمة Frida الأصلي بتتغير بين الإصدارات، وبعض مكونات ويندوز/AV ممكن تحمّل WININET شرعيًا: راقب `dll_group` على أجهزة الطلبة قبل ما تعتمد عليها.
5. **نمو RWX:** مفيش تغيير (`rwxCorroborationGrowth = 2` شغّال كمؤيّد). المطلوب بس قياس القيم على أجهزة الطلبة (libmpv وWARP ممكن يحجزوا RWX شرعيًا).

في اللوج: `ftDiag=[... mlatch=<hex>:mapped]` و`mappedLatch=thread:<hex>:mapped` و`dllGroup=lz32+cabinet+wininet`.

## فحص حاملي الـ handles (`handle_holders`)
- بيدوّر على عمليات *برّه* عمليتنا ماسكة handle علينا بصلاحيات حقن (`PROCESS_CREATE_THREAD` أو `VM_OPERATION`+`VM_WRITE`). أدوات الحقن لازم تفتحه وبتفضل ماسكاه طول الجلسة، فمش معتمد على أي اسم.
- بيشتغل في thread المراقبة كل ~7–13 ثانية. اللقطة: `NtQuerySystemInformation(SystemExtendedHandleInformation)`. لو عنوان الكائن مخفي (ويندوز الأحدث لغير الأدمن) بيرجع لـ `DuplicateHandle` + `GetProcessId` بسقف 600 محاولة و250ms.
- مستبعد: عمليتنا، الأب، ملفات ويندوز، مجلد التطبيق، وأسماء قايمة الثقة. المؤكَّد = نفس العملية في لقطتين متتاليتين.
- في Dart: فئة `env` (مؤيّد). بيحجب بس لو اتجمّع مع إشارة من فئة تانية (ذاكرة / threads / تعديل كود). مفتاح اللوحة: `handle_holders` (افتراضي مفعّل + تقارير، لازم يتضاف في الباك إند).
- في اللوج: `handleHolders=N(<name>(<pid>):0x<access>) hhInfo=[h=.. pt=.. obj=ok|hidden cand=.. dup=ok/tried denied=.. noRes=.. matched=.. parent=.. trusted=.. noPath=.. cap=.. ms=.. holders=.. confirmed=.. cur=[...]]`.
  - `obj=hidden` = عنوان الكائن مخفي والفحص ماشي بـ DuplicateHandle. `denied` كبير = عمليات محمية مقدرناش نفتحها. `cap=1` = وصلنا لسقف الوقت/العدد.
  - `cur=[...]` فيها العمليات المشبوهة حتى قبل التأكيد، وده اللي هتعايرله القايمة الموثوقة لو AV أو أداة شرعية ظهرت.

## إزاي تعرف المشكلة كانت فين من اللوج
في سطر `native` في `startup.log` شوف `ftDiag=[t=.. self=.. openFail=.. qFail=..(0x..) noAddr=.. inMod=.. gone=.. trusted=.. flagged=..]`:
- `qFail=0` و`inMod+trusted+gone+flagged` قريبين من `t-self` = الفحص شغّال فعلًا.
- `BLIND:` أو `qFail` كبير (مثلًا `0xC0000022`) = الاستعلام عن عنوان البداية بيتمنع (مشكلة صلاحية).
- `flagged>0` مع Frida = اتلقط thread برّه الموديولات. `gone>0` = الذاكرة اتحرّرت قبل الفحص.

## تشخيص بلاغات `export_hooks_info` و `text_mismatch` (2026-12)

- البلاغين دول بقوا بيبعتوا `custom_keys.structural_detail`:
  - `exp: mod!func mem=<16 بايت> disk=<16 بايت> ->module` (أول 3 exports متعدّلة بس مش trampoline في ذاكرة مش image). `->(not_jmp)` = التعديل مش قفزة.
  - `text module:+0xPAGE rva=0x.. ndiff=N/LEN mem=.. disk=..` — `ndiff` صغير (1–8) = patch/hook، كبير = حاجة تانية.
- ⚠️ إصلاح: `DecodeJumpTarget` كانت بتحسب القفزات النسبية (E9 / FF 25) من عنوان النسخة المحلية مش من عنوان الدالة الحقيقي، فالوجهة كانت غلط. دلوقتي بتاخد العنوان الحقيقي. ممكن يظهر `export_hooks` (قوي) على أجهزة فيها hook لـ AV/EDR بيروح لذاكرة private كان بيفلت قبل كده؛ لو ظهر false positive حوّل `export_hooks` «مراقبة فقط» من اللوحة.

## نسخة واحدة + تخزين Hive

- `main.cpp`: mutex اسمه `Local\MedaadWindowsApp.SingleInstance` (بعد `EnsureUsableGraphics`)؛ النسخة التانية بترجّع نافذة الأولى للمقدمة وتخرج.
- `StorageService`: الصناديق بقت في `%LOCALAPPDATA%\Medaad\hive` (بدل Documents) مع ترحيل تلقائي، وأخطاء قفل الملف (errno 32/33) بتتعاد ٦ مرات وما بتمسحش الصندوق أبدًا.
