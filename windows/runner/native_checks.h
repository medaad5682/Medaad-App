#ifndef RUNNER_NATIVE_CHECKS_H_
#define RUNNER_NATIVE_CHECKS_H_

#include <string>
#include <vector>

// 🔒 [المرحلة 2] فحوصات أمان native (كانت في Dart عبر FFI):
//  - بند 7: كشف debugger، فحص الموديولات المحمّلة (DLL غريب / Frida).
//  - بند 9: كشف VM من CPUID (اسم الـ hypervisor) وأسماء كروت الشاشة.
//  - بند 10: بصمة عتاد مركّبة (MachineGuid + SMBIOS UUID + رقم قرص).
//
// ليه native؟ كود Dart/FFI أسهل في الـ hooking والتعديل من كود C++ جوّه الـ exe
// بنقاط استدعاء كتير. وكمان الفحص ما بيحتاجش يفتح handle للعملية (PEB walk)،
// فبيفضل شغّال حتى لو HARDEN_PROCESS_DACL مفعّل.

struct NativeCheckResult {
  // debugger: أي إشارة من الفحوصات المستقلة دي بتكفي.
  bool debugger = false;
  std::string debugger_signal;  // peb / present / remote / port / object / flags

  // Frida: اسم الموديول لو اتلقى.
  bool frida = false;
  std::string frida_module;

  // أول DLL محمّل من مكان غير موثوق (مش مجلد التطبيق ولا مجلد ويندوز، ومش في
  // قايمة الاستثناءات). فاضي لو مفيش.
  std::string untrusted_name;
  std::string untrusted_path;

  // عدد الموديولات المحمّلة (عملية حقيقية عمرها ما تكون 0).
  int module_count = 0;

  // إشارة VM لو اتلقت: "cpuid:<vendor>" أو "gpu:<marker>"؛ فاضي لو مفيش.
  std::string vm_signal;

  // 🔒 [المرحلة 2 - ٢] hook على دالة حساسة: بايتات أول الدالة في الذاكرة مختلفة عن
  // نسختها على القرص ومش مجرد قفزة لموديول نظام. "patch:<func>" أو "eat:<func>".
  // فاضي = سليم أو مش قادرين نحكم.
  std::string hook_signal;

  // 🔒 [المرحلة 2 - ٣] مناطق الذاكرة الخاصة (MEM_PRIVATE) القابلة للتنفيذ.
  // ⚠️ العدد الكلي مش مؤشر مفيد (محرك Dart وتعريفات الكارت بتحجز كود تنفيذي
  // بشكل طبيعي)، المعتمد هو نمو عدد مناطق RWX بالنسبة لأول فحص (يحسبه Dart).
  int exec_private_regions = 0;
  int rwx_private_regions = 0;
  int rwx_private_kb = 0;

  // 🔒 [إضافة] أول thread بتاع عمليتنا لقينا عنوان بدايته (Win32 start address)
  // مش واقع جوّه نطاق أي موديول محمّل معروف (من ListModules). كود اتحقن
  // بـ manual mapping (زي حقن Frida الافتراضي على ويندوز، اللي عمدًا مش
  // بينادي LoadLibrary عشان يفضل غير ظاهر في فحص الموديولات فوق) لازم يشغّل
  // thread خاص بيه في وقت ما، وبداية الـthread ده (عكس أي كود ينفّذه بعدين)
  // بتفضل برّه كل المديولات المعروفة مهما حاول يستخفي.
  // "thread:<hex>" لو اتلقى، أو فاضي = سليم / مقدرناش نحكم (fail-open).
  // ⚠️ إشارة ضعيفة عمدًا (مش "strong"): نظريًا ممكن يحصل false positive مع
  // بعض أدوات الـ thread pool أو drivers غريبة ما جرّبناهاش، فمتعاملة زي أي
  // إشارة ضعيفة تانية في السياسة (تتبلّغ، وتتحجب بس لو اتكررت — راجع
  // security_policy.dart) لحد ما تتجمّع تقارير كافية تأكد مفيش false positives.
  std::string foreign_thread_signal;
};

// [trusted_name_markers]: أجزاء أسماء (lowercase) لـ DLLs شرعية بتتحقن في كل
// العمليات (Steam overlay...). بتيجي من Dart (مصدر واحد: TamperGuard).
NativeCheckResult RunNativeChecks(
    const std::vector<std::string>& trusted_name_markers);

struct HardwareFingerprint {
  // كل واحد = SHA-256 مملّح (hex، 32 حرف). فاضي = العنصر ده مش متاح.
  std::string machine_guid;
  std::string smbios_uuid;
  std::string disk_serial;
  // SHA-256 للتلاتة معًا (للي موجود منهم).
  std::string composite;
};

// [include_disk=false] بيتخطّى فتح \\.\PhysicalDrive0 (أبطأ خطوة، ومعرّف الجهاز
// ما بيستخدمش رقم القرص). في الحالة دي disk_serial فاضي و composite بيتحسب من
// غير القرص (ما تستخدمهوش للمقارنة مع composite الكامل).
HardwareFingerprint GetHardwareFingerprint(bool include_disk = true);

#endif  // RUNNER_NATIVE_CHECKS_H_
