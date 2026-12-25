#ifndef RUNNER_DEVICE_ID_STORE_H_
#define RUNNER_DEVICE_ID_STORE_H_

#include <string>

// 🔒 [حماية الذاكرة - device id] مخزن معرّف الجهاز جوّه الـ runner (C++).
//
// المعرّف بيتحسب من العتاد مرة واحدة (EnsureFromHardware) وبيتخزّن في الذاكرة
// **مشفّر**:
//   • الأساسي: CryptProtectMemory(SAME_PROCESS) — مفتاحه بيديره النظام ومش
//     موجود جوّه ذاكرة العملية، فـ memory dump أو سكان للـ heap مش هيلاقي
//     النص الصريح.
//   • الاحتياطي (لو CryptProtectMemory فشل): XOR بمفتاح عشوائي لكل تشغيل
//     (BCryptGenRandom).
// النص الصريح مابيتكوّنش إلا لحظة Get()، والمستدعي لازم يمسح الناتج
// (SecureZeroMemory) بعد الاستخدام. Dart مابيحتفظش بأي نسخة طويلة العمر.
//
// ⚠️ حد معروف: أي كود شغّال جوّه نفس العملية (hook على Get أو على الـ
// MethodChannel) يقدر يشوف القيمة وقت فك التشفير. ده بيقلّل نافذة الظهور في
// الذاكرة، مش بيمنع الـ hooking.
namespace device_id_store {

// بيحسب المعرّف من العتاد (MachineGuid + SMBIOS UUID، من غير قرص) ويخزّنه
// مشفّر لو مفيش معرّف متخزّن. بيرجع true لو فيه معرّف متخزّن بعد النداء.
bool EnsureFromHardware();

// 🔒 آخر حل **ثابت** (بدل أي معرّف عشوائي لكل تشغيل): معرّف عشوائي بيتولّد مرة
// واحدة، بيتشفّر بـ DPAPI (مربوط بمستخدم ويندوز + الجهاز) ويتحفظ في
// HKCU\\Software\\MedaadApp\\Security. بعد كده كل تشغيل بيقراه من نفس المكان
// فيطلع نفس القيمة. نسخ ملفات التطبيق لجهاز تاني ما بينقلش الهوية (الـ blob
// مش هيتفك هناك). false = ماقدرناش نقرا ولا نكتب → مفيش معرّف ثابت.
bool EnsurePersistedFallback();

// بيخزّن معرّف احتياطي حسبته Dart (مسار legacy / عشوائي) لو مفيش معرّف
// متخزّن. [source] وصف للّوج بس. بيرجع true لو فيه معرّف متخزّن بعد النداء.
bool SetFallback(const std::string& id, const std::string& source);

// true لو فيه معرّف متخزّن.
bool HasId();

// مصدر المعرّف: "hardware" / "legacy-registry" / "persisted-dpapi" (أو "").
std::string Source();

// بيفك تشفير المعرّف في [out]. false لو مفيش معرّف. **المستدعي بيمسح [out]**.
bool Get(std::string* out);

}  // namespace device_id_store

#endif  // RUNNER_DEVICE_ID_STORE_H_
