#ifndef RUNNER_STRUCTURAL_CHECKS_H_
#define RUNNER_STRUCTURAL_CHECKS_H_

#include <string>

// 🔒 [المرحلة ١ + ٤ من خطة الحماية] فحوصات بنيوية: بتبني الكشف على حاجات *لازم
// تحصل* عشان الحقن يشتغل (كود تنفيذي مش مربوط بملف، تعديل في كود موجود)، مش على
// أسماء. الأسماء (thread names / pipe) موجودة كمؤيّد بس.
//
// الفحوصات (كلها بتتنفّذ في thread مراقبة خاص بتوقيت عشوائي، + لقطة سريعة من
// RunNativeChecks — مكانين وتوقيتين مختلفين):
//   1) ذاكرة تنفيذية غير مربوطة بملف: MEM_PRIVATE + MEM_MAPPED (بالعدد والـ KB).
//      MEM_MAPPED تحديدًا كان صفر في الـ baseline وبقى ٣ allocations (~٣٤MB) مع
//      كل سيناريوهات Frida في بيانات الفحص.
//   2) PE header (MZ/PE) في allocation غير image وفيه صفحات تنفيذية = كود محمّل
//      يدويًا (reflective / manual mapping / section mapping).
//   3) hooks على *كل* exports في ntdll/kernelbase/kernel32/user32/win32u (مش بس
//      القايمة الحرجة): بايتات الدالة في الذاكرة غير بايتات الملف على القرص +
//      قفزة لوجهة مش في أي image.
//   4) سلامة .text (وكل section تنفيذي) لكل موديول من مجلد التطبيق (الـ exe و
//      flutter_windows.dll وlibmpv...) مقابل الملف على القرص (اللي نفسه متحقق
//      منه بالمانيفست الموقّع في integrity_check). بيغطّي كود الفاحص نفسه كمان.
//   5) مؤيّدين بس: أسماء threads (GetThreadDescription) و pipes باسم frida-*.
//
// ⚠️ مقصود: كل فحص بيرجّع أرقام/إشارات بس. قرار الحجب في Dart (security_monitor)
// وبيتجمّع على فئات مستقلة (راجع SecurityPolicy). ومفاتيح كل فحص جديد بتبدأ
// "مراقبة فقط" (security_config.dart) لحد ما تقيس الـ baseline على أجهزة حقيقية.

#ifndef STRUCTURAL_CHECKS
#define STRUCTURAL_CHECKS 1
#endif

// 🧪 positive control (اختبار إن الفحص بيمسك حاجة معروفة). false في أي بناء
// release. بيتفعّل من CMake بمتغير بيئة DETECTION_SELFTEST=1 (build تجريبي بس).
// بيعمل thread بعنوان بداية في ذاكرة private + منطقة MEM_MAPPED تنفيذية بـ PE header
// وهمي، وبيكتب في اللوج PASS/FAIL لكل واحد.
#ifndef DETECTION_SELFTEST
#define DETECTION_SELFTEST 0
#endif

struct NativeCheckResult;

// بيشغّل thread المراقبة (مرة واحدة؛ آمن يتنادى أكتر من مرة). بيتنادى من main()
// بعد VerifyAppIntegrity.
void StartStructuralWatchdog();

// بيتنادى من RunNativeChecks: لقطة سريعة (ذاكرة + أسماء threads) من thread
// المستدعي + نسخ آخر حالة من thread المراقبة في [r].
void FillStructuralResult(NativeCheckResult* r);

// معرّف البناء (تاريخ/وقت التجميع + BUILD_ID لو اتمرّر) — بيتكتب في اللوج عشان
// نتأكد إن النتيجة بتاعة البناء الصح.
std::string BuildIdString();

// بيتنادى مرة واحدة في البداية. no-op إلا لو DETECTION_SELFTEST=1.
void RunDetectionSelfTest();

#endif  // RUNNER_STRUCTURAL_CHECKS_H_
