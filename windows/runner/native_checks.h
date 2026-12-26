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
  // ممكن تكون أكتر من دالة: "patch:A,eat:B,+2" (أول ٦ + عدّاد الباقي).
  std::string hook_signal;

  // 🔒 [توسعة فحص الـ hooks] نفس الصيغة بس للدوال اللي مضادات الفيروسات/EDR
  // بتعمل عليها hooks شرعية (ذاكرة/عمليات/ملفات/registry/تحميل DLLs). للتشخيص
  // والتقارير فقط — Dart ما بيحجبش عليها أبدًا.
  std::string hook_info;

  // 🔒 [المرحلة 2 - ٣] مناطق الذاكرة الخاصة (MEM_PRIVATE) القابلة للتنفيذ.
  // ⚠️ العدد الكلي مش مؤشر مفيد (محرك Dart وتعريفات الكارت بتحجز كود تنفيذي
  // بشكل طبيعي)، المعتمد هو نمو عدد مناطق RWX بالنسبة لأول فحص (يحسبه Dart).
  int exec_private_regions = 0;
  int rwx_private_regions = 0;
  int rwx_private_kb = 0;

  // 🔒 [إضافة] أخطر thread بتاع عمليتنا لقينا عنوان بدايته (Win32 start address)
  // مش واقع جوّه نطاق أي موديول محمّل معروف (من ListModules). كود اتحقن
  // بـ manual mapping (زي حقن Frida الافتراضي على ويندوز، اللي عمدًا مش
  // بينادي LoadLibrary عشان يفضل غير ظاهر في فحص الموديولات فوق) لازم يشغّل
  // thread خاص بيه في وقت ما، وبداية الـthread ده بتفضل برّه كل المديولات
  // المعروفة مهما حاول يستخفي.
  //
  // 🔒 [تحسين الدقة] العنوان لوحده مش كفاية للحكم، فبنصنّف مصدر الذاكرة
  // (VirtualQuery واحد على العنوان ده بس):
  //   "thread:<hex>:private" = MEM_PRIVATE (مش مربوطة بملف) ← توقيع manual
  //                            mapping الحقيقي، ودي الوحيدة اللي تستاهل تتصعّد.
  //   "thread:<hex>:image"   = MEM_IMAGE غير موثوق (أو مسار مجهول): مسار الملف في
  //                            foreign_thread_path. الموثوق (مجلد التطبيق /
  //                            ويندوز / قايمة الأسماء / توقيع صالح) بيتجاهل تمامًا
  //                            ومش بيطلع هنا أصلًا.
  //   "thread:<hex>:mapped"  = MEM_MAPPED (section مش image).
  //   "thread:<hex>:unknown" = VirtualQuery فشل / نوع غير معروف.
  // فاضي = سليم / مقدرناش نحكم (fail-open).
  // ⚠️ التأكيد (نفس العنوان في فحصين متتاليين) والدمج مع إشارات تانية بيتم في Dart
  // (security_monitor.dart) — الـ native بيرجّع لقطة واحدة بس.
  std::string foreign_thread_signal;

  // مسار الملف (UTF-8) لو النوع image (فاضي لو غير معروف/مش image).
  std::string foreign_thread_path;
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
