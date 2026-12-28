#ifndef RUNNER_INTEGRITY_CHECK_H_
#define RUNNER_INTEGRITY_CHECK_H_

#include <string>
#include <vector>

// 🔒 [المرحلة 1 - بند 1] فحص سلامة ملفات التطبيق قبل تشغيل الـ engine.
//
// الـ workflow بيولّد بعد البناء ملفين جنب الـ exe:
//   integrity.manifest : سطر لكل ملف في Release:  <sha256 hex>␠␠<relative/path>
//   integrity.sig      : توقيع ECDSA P-256 / SHA-256 (64 بايت، r||s) للمانيفست
// والمفتاح العام (INTEGRITY_PUBKEY_HEX = X||Y بـ hex، 128 حرف) بيتضمّن في الـ
// exe وقت البناء (راجع runner/CMakeLists.txt).
//
// الفحص بيتأكد من: (1) توقيع المانيفست، (2) SHA-256 لكل ملف مذكور (exe، data/
// app.so، flutter_windows.dll، libmpv، باقي الـ DLLs...)، (3) إن مفيش DLL/EXE/SO
// زيادة مش في المانيفست (زي DLL مزروع جنب التطبيق).
//
// ⚠️ حدّه: ده بيصعّب التعديل بس مش بيمنعه — مهاجم بيعدّل الـ exe نفسه (ويشيل
// الفحص) يقدر يتجاوزه. لو لقيت الفحص فاشل عند طلاب أبرياء، شغّله "تقارير فقط"
// (INTEGRITY_ENFORCE=0) الأول.

#ifndef INTEGRITY_PUBKEY_HEX
#define INTEGRITY_PUBKEY_HEX ""
#endif

// 1 (الافتراضي - أقصى حماية) = لو الفحص فشل، التطبيق يقفل (0xE2A1). 0 = تسجيل وتقرير فقط.
// (لو مفيش مفتاح عام اتضمّن وقت البناء، الفحص not_configured ومفيش قفل.)
#ifndef INTEGRITY_ENFORCE
#define INTEGRITY_ENFORCE 1
#endif

struct IntegrityResult {
  enum class Status {
    kNotConfigured,  // مفيش مفتاح عام اتضمّن وقت البناء (بناء محلي)
    kOk,
    kFailed,
  };
  Status status = Status::kNotConfigured;
  // سبب قصير ثابت: manifest_missing / bad_signature / hash_mismatch /
  // file_missing / unexpected_file / manifest_invalid / key_invalid / io_error
  std::string reason;
  // اسم/مسار نسبي للملف اللي فشل (جوّه مجلد التطبيق — مفيش بيانات شخصية).
  std::string detail;
};

// بيفحص مجلد التطبيق [app_dir] (مجلد الـ exe). آمن للاستدعاء مرة واحدة في البداية.
IntegrityResult VerifyAppIntegrity(const std::wstring& app_dir);

// آخر نتيجة اتحسبت (لو لسه ما اتحسبتش: kNotConfigured).
const IntegrityResult& LastIntegrityResult();

// 🔒 [المرحلة 2 - ٦] إعادة فحص خفيفة أثناء التشغيل (قبل العمليات الحساسة). بتقارن
// حجم/وقت تعديل كل ملف في المانيفست بلقطة اتاخدت وقت الفحص الناجح الأول، وبتعيد
// حساب SHA-256 للملفات اللي اتغيّرت بس (لو المانيفست/التوقيع نفسهم اتغيّروا
// بتعيد الفحص الكامل)، وبتدوّر على DLL/EXE/SO زيادة. لو الفحص الأول ماكانش ناجح
// (not_configured أو فشل) بترجّع نفس نتيجته.
// ⚠️ حدّها: مهاجم بيعدّل ملف ويرجّع نفس الحجم ووقت التعديل مش هيتلقط هنا (الفحص
// الكامل بيحصل عند كل تشغيل).
IntegrityResult RecheckAppIntegrity();

// 🔒 [سياسة الثقة] نسخة من قايمة الملفات اللي المانيفست الموقّع ذكرها واتحقق
// من الـ hash بتاعها فعلًا في أول فحص ناجح (مسارات نسبية lowercase بـ "\\").
// بترجّع false (والقايمة فاضية) لو الفحص ما نجحش أو مفيش مانيفست (بناء محلي).
// بتتاخد مرة واحدة وقت الإقلاع وبتتجمّد: مش بتتحدّث لو الملفات اتغيّرت بعدها.
bool GetVerifiedBinaryList(std::vector<std::wstring>* out);

#endif  // RUNNER_INTEGRITY_CHECK_H_
