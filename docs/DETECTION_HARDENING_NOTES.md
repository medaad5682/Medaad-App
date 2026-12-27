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
