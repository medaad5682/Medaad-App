# ملاحظات تنفيذ خطة الحماية (الفحوصات البنيوية)

> ⚠️ الباتش ده **اتكتب من غير ما يتبني أو يتشغّل** (مفيش MSVC/Dart هنا). الملف الجديد
> `structural_checks.cpp` اتعمله syntax-check بـ g++ مع headers وهمية بس. ابنيه في الـ CI
> وجرّبه على جهاز تجريبي قبل أي حاجة.

## اللي اتنفّذ

| المرحلة | الحالة |
|---|---|
| ٠ تشخيص | ✅ إصلاح فتح الـ thread (THREAD_QUERY_INFORMATION) + عدّادات `ftDiag=[...]` + build id + positive control (`DETECTION_SELFTEST=1`). ❌ لسه: تظبيط سكربت `frida_footprint.py` (مقارنة B مقابل baseline B وفلترة اللوج بالتوقيت). |
| ١ بنيوي | ✅ MEM_MAPPED/PRIVATE تنفيذي بالـ KB، PE في ذاكرة غير image، hooks على كل exports في 5 DLLs، `.text` مقابل القرص. ❌ لسه: تأكيد الـ foreign thread بفحص الـ stack. |
| ٢ تجميع | ✅ فئات memory / threads / code_mod / env، فئتين = حجب لاصق (`instrumentation_confirmed`)، فئة واحدة = تسجيل وتقرير، وسطر dry-run `WOULD BLOCK`. |
| ٣ مؤيّدات | ✅ `debugger(flags)` والأب غير المسموح بقوا مؤيّدين بس (ثوابت في `security_policy.dart` تقدر ترجّعها)، أسماء threads/pipes مؤيّد، `HARDEN_DYNAMIC_CODE` تجربة افتراضي 0، `ablationDisableNameChecks`. |
| ٤ حماية الفاحص | ✅ thread مراقبة بتوقيت عشوائي + لقطة من thread الفحص الدوري، `.text` الـ exe بيغطّي كود الفاحص نفسه، نبض واقف/مش شغّال = `structural_watchdog` (fail-closed لما تفعّله). |
| ٥ السيرفر | ❌ مش في الريبو ده. |

## قبل ما تفعّل أي حجب
1. الـ ids الجديدة لازم تتضاف في `windowsSecurityConfigHelper.js` في الباك إند: `structural_memory`, `export_hooks`, `text_integrity`, `structural_names`, `structural_watchdog` (كلها افتراضيًا مراقبة فقط).
2. في تجربة الفوتبرنت كان السيرفر مقفّل `debugger` و`code_injection` و`parent_process` (ظاهر في `enabledDiff` في اللوج)، فده جزء من سبب إن attach/spawn من غير hooks عدّى. أعد التجربة بيهم مفعّلين.
3. خلّي الفحوصات الجديدة report-only أسبوع، وراجع أحداث `structural_memory` / `export_hooks_info` / `text_mismatch` / `would_block`.

## اختبار
- **Positive control:** ابنِ بـ `DETECTION_SELFTEST=1` (بناء تجريبي بس!) وشوف في startup.log `selftest=armed ft=PASS pe=PASS`.
- **Ablation:** خلّي `ablationDisableNameChecks = true` في بناء تجريبي وأعد سكربت الـ footprint على 16.x و17.x (attach/spawn، مع hooks ومن غيرها).

## متغيرات الـ workflow (ما اتعدّلتش هنا: الـ push من unzip-file.yml بيترفض لو لمس .github/workflows)
أضف في `windows_build.yml` في خطوة الـ env:
```
BUILD_ID: ${{ github.sha }}
DETECTION_SELFTEST: ${{ vars.DETECTION_SELFTEST }}   # سيبه فاضي في الـ release
HARDEN_DYNAMIC_CODE: ${{ vars.HARDEN_DYNAMIC_CODE }} # 0 افتراضي؛ غالبًا بيكسر Flutter AOT/الـ GPU
```
(الـ CMake بيقرا من البيئة، ولو مش متمرّرين الافتراضي آمن.)
