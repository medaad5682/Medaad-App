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

HardwareFingerprint GetHardwareFingerprint();

#endif  // RUNNER_NATIVE_CHECKS_H_
