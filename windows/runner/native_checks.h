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
  // نسختها على القرص ومش مجرد قفزة لموديول نظام. "patch:<func>" أو "eat:<func>"،
  // أو "iat:<func>" = خانة جدول الاستيراد (IAT) بتاع الـ exe نفسه بتشاور على عنوان
  // غير العنوان الحقيقي (الدالة الأصلية ممكن تكون نضيفة تمامًا).
  // فاضي = سليم أو مش قادرين نحكم.
  // ممكن تكون أكتر من دالة: "patch:A,eat:B,+2" (أول ٦ + عدّاد الباقي).
  std::string hook_signal;
  // 🔒 أصحاب الـ hooks اللي فوق (الموديول اللي القفزة رايحة له + اسم الشركة من
  // Version Info)، مفصولين بـ ";" وأقصاها ٣ + عدّاد: "avghookx.dll(AVG Technologies)".
  // "private-memory" = العنوان مش في أي موديول (غالبًا trampoline محقون).
  // فاضي = ما قدرناش نحدد (مثلًا بايتات مبدّلة مش قفزة).
  std::string hook_signal_owners;

  // 🔒 [تقوية فحص الـ hooks] مراقب مستمر (thread خاص، كل ~120-280ms) بدل الاعتماد
  // على الفحص الدوري (4-7 ثواني) بس. أول ما أي دالة حرجة تتلقى فيها hook بيتسجّل
  // "latch" دايم (مش بيتصفّر حتى لو الـ hook اتشال بعدها بمللي ثواني). نفس صيغة
  // hook_signal ("patch:A,eat:B"). فاضي = مفيش hook اتلقط من أول تشغيل المراقب.
  std::string hook_latched;
  std::string hook_latched_owners;  // أصحاب الـ hooks في الـ latch (نفس صيغة hook_signal_owners)
  int hook_latched_hits = 0;  // كام مرة المراقب لقط hook (مؤشر استمراريته)
  // false = المراقب ما اشتغلش (CreateThread فشل): fail-open بس بيتسجّل.
  bool hook_watchdog_active = false;
  // عدّاد نبض (بيزيد كل دورة). Dart بيعتبر المراقب واقف لو فضل ثابت في فحصين
  // متتاليين (thread اتعمله suspend/kill = محاولة تعمية).
  int hook_watchdog_beat = 0;

  // 🔒 [توسعة فحص الـ hooks] نفس الصيغة بس للدوال اللي مضادات الفيروسات/EDR
  // بتعمل عليها hooks شرعية (ذاكرة/عمليات/ملفات/registry/تحميل DLLs). للتشخيص
  // والتقارير فقط — Dart ما بيحجبش عليها أبدًا.
  std::string hook_info;
  std::string hook_info_owners;  // أصحاب الـ hooks في hook_info — بيفرّق AV/EDR (false positive) عن أداة حقن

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

  // 🔒 [تقوية الـ threads] true = الـ thread ده (بدايته في MEM_PRIVATE) اتأكّد في native
  // بفحصين من thread المراقبة (أو الكود لسه موجود بعد ما الـ thread خلص) واتعمله
  // latch دايم. Dart بيعتبره مؤكَّد فورًا من غير ما يستنى فحصين تانيين.
  bool foreign_thread_latched = false;

  // 🔒 [فحص حاملي الـ handles] عدد العمليات (برّه عمليتنا، غير الأب/ويندوز/المجلد/
  // الموثوق) اللي ماسكة handle علينا بصلاحيات حقن *ومؤكَّدة في لقطتين متتاليتين*.
  // [handle_holders_first] = "<name>(<pid>):0x<access>". [handle_holders_info] = أرقام
  // التشخيص أو early:<reason> (فاضي لو المراقب لسه ما لقطش).
  int handle_holders = 0;
  std::string handle_holders_first;
  std::string handle_holders_info;

  // 🔒 [بند 3] تأكيد الـ foreign thread بعيّنة حيّة من RIP/EIP. DetectForeignThreadStart
  // فوق بيعتمد على عنوان البداية *المسجّل وقت إنشاء الـ thread*، وده بيتزيّف (thread
  // يبدأ بعنوان شرعي في ntdll/kernel32 وبعدين التنفيذ يتحوّل لكود محقون في ذاكرة
  // private). هنا بنعمل SuspendThread → GetThreadContext → ResumeThread (مرة كل ~15
  // ثانية، لـ threads بدايتها في ntdll/kernel32/kernelbase بس، ومن غير الـ thread
  // الرئيسي) ونقارن RIP الحالي بنطاقات الموديولات.
  //   live_rip_signal  : "rip:<allocation-base hex>:private" — اتلقطت نفس منطقة
  //                      الذاكرة في عيّنتين متتاليتين (دايم، مش بيتصفّر).
  //   live_rip_pending : نفس الصيغة لكن أول رصد بس (لسه ما اتأكدش) — للتشخيص.
  // فاضي = سليم / مقدرناش نحكم (fail-open).
  std::string live_rip_signal;
  std::string live_rip_pending;

  // 🔒 [تطوير ١] LdrRegisterDllNotification — بيتسجّل *مرة واحدة* في main()
  // قبل أي حاجة تانية (راجع RegisterDllLoadMonitor تحت)، ومستقل تمامًا عن
  // توقيت أي لقطة دورية: كل موديول بيتحمّل في حياة العملية بيتفحص فورًا لحظة
  // تحميله جوّه الـloader lock نفسه. ده بيقفل بالظبط الفجوة الزمنية اللي خلّت
  // foreign_thread وuntrusted_module يفوّتوا موديول Frida المعاد تسميته في
  // حالة `frida -f` (الموديول بيتحمّل بـLoadLibrary عادي باسم عشوائي، مش
  // manual-mapped، فمش بيبان في أي لقطة بعدها لأن threads بتاعه واقعة جوّه
  // نطاقه هو بالظبط).
  // ⚠️ حدود الآلية (بالتصميم): بتتنادى بس لما الـ Windows loader نفسه يحمّل موديول.
  // الـ manual mapping (حقن Frida الافتراضي على ويندوز) بيتفادى الـ loader تمامًا
  // فمفيش إشعار هيتولّد له أبدًا — مغطّى بـ foreign_thread والذاكرة الخاصة
  // القابلة للتنفيذ، مش هنا. راجع التعليق فوق DllNotifyCallback في native_checks.cpp.
  // ⚠️ الفحص جوّه الكولباك *مبسّط عمدًا* (مسار/اسم بس، من غير IsModuleSigned):
  // أي I/O أو قفل تاني جوّه الـloader lock خطر (deadlock محتمل). يعني
  // "untrusted" هنا معناها "برّه app_dir/win_dir/الماركرز المعروفة"، مش بالضرورة
  // "اتأكد إنه مش موقّع" — ده بيتأكد بعدين لو احتجت في المسار العادي.
  std::string dll_notify_untrusted_name;  // أول موديول اتبلّغ عنه (منذ الإقلاع)
  std::string dll_notify_untrusted_path;
  int dll_notify_untrusted_count = 0;  // كام موديول untrusted من أول تشغيل التطبيق
  int dll_notify_total_count = 0;      // كل الموديولات (تشخيص/فحص صحة)
  bool dll_notify_active = false;  // false = API مش متاحة أو التسجيل فشل: fail-open
  // 🔒 [بصمة مجموعة DLLs] مؤيّد ضعيف بس (فئة env في Dart)، **مش حاجب لوحده أبدًا**:
  // لو 3 من 4 (lz32 / cabinet / wininet / winhttp) اتحمّلوا بالـ loader خلال ثانية
  // واحدة (latched لحد نهاية العملية). دي بصمة Frida الأصلي مع الـ attach (والتطبيق
  // نفسه مش بيستخدمها)، لكنها بتتغير بين إصدارات Frida، وبعض مكونات ويندوز/AV ممكن
  // تحمّل WININET/WINHTTP شرعيًا. فاضي = ما اتحققش الشرط. الصيغة: "lz32+cabinet+wininet".
  std::string dll_group_hit;

  // 🔒 [شبكة أمان] أول thread بدايته في MEM_MAPPED *تنفيذية* (مش image) ومؤكَّد بـ latch
  // منفصل (راجع g_ftl_m_* في native_checks.cpp). الصيغة "thread:<hex>:mapped" أو فاضي.
  // حقل مستقل عن foreign_thread_signal عمدًا (مؤيّد في Dart، مش حاجب لوحده).
  std::string mapped_latched_thread;

  // 🔒 [تطوير ٢] العملية الأب — إشارة **مؤيّدة بس**، عمدًا بلا حجب مستقل بيها
  // (راجع الشرح في security_monitor.dart: مساحة false positive حقيقية —
  // cmd.exe/PowerShell/Windows Terminal لانشرات شرعية شائعة جدًا). المصدر:
  // PROCESS_BASIC_INFORMATION.InheritedFromUniqueProcessId، بيتسجّل مرة واحدة
  // وقت إنشاء العملية ومش بيتغيّرش. ⚠️ fail-open بالكامل: العملية الأب بتخلص
  // بشكل طبيعي جدًا (الـshell اللي شغّل التطبيق وقفل)، فده لوحده مش دليل.
  std::string parent_process_name;
  std::string parent_process_path;
  bool parent_process_suspicious = false;  // اسم من قايمة ضيقة (أدوات فريدا بس)
  bool parent_process_unknown = false;     // خلصت/مقدرناش نوصلها
  // 🔒 [allowlist] true = الأب معروف (مش unknown) *ومش* من الأباء المسموحين:
  // explorer.exe الأصلي (%SystemRoot%\\explorer.exe — بيغطي الـexe / shortcut /
  // pin to start / pin to taskbar / pin to desktop / Win+R) أو نفس الـexe
  // (RelaunchSelf). unknown دايمًا بيبقى false هنا (fail-open).
  bool parent_process_not_allowed = false;

  // 🔒 [المرحلة ٠ - تشخيص] عدّادات فحص الـ foreign thread (أو سبب أي early return)،
  // ومعرّف البناء. لو الفحص «أعمى» (كل الـ threads فشل فتحها/الاستعلام عنها) بتبدأ
  // بـ "BLIND:"، ولو وقف بدري بتبدأ بـ "early:" — Dart بيبلّغ عنهم (foreign_thread_blind).
  std::string foreign_thread_diag;
  std::string build_id;

  // 🔒 [المرحلة ١ - فحوصات بنيوية] راجع structural_checks.h.
  // thread المراقبة شغّال؟ (false = CreateThread فشل: fail-open بس بيتسجّل)
  bool structural_active = false;
  // عدّاد نبض (بيزيد كل دورة). Dart بيعتبر المراقب واقف لو فضل ثابت (تعمية).
  int structural_beat = 0;
  // ذاكرة تنفيذية غير مربوطة بملف (private + mapped): آخر قيمة.
  int nonimage_exec_allocs = 0;
  int nonimage_exec_kb = 0;
  // MEM_MAPPED التنفيذية بس (peak من بداية التشغيل): كانت ٠ في الـ baseline.
  int mapped_exec_allocs = 0;
  int mapped_exec_kb = 0;
  // allocations غير image فيها PE header + صفحات تنفيذية (peak).
  int pe_nonimage_exec = 0;
  std::string pe_nonimage_first;
  // مؤيّدين بس (أسماء): threads باسم gum-js-loop/gmain/gdbus/pool-*، وpipes باسم frida-*.
  int frida_thread_names = 0;
  std::string frida_thread_names_first;
  int frida_pipes = 0;
  // exports (ntdll/kernelbase/kernel32/user32/win32u) متعدّلة بقفزة لذاكرة مش image
  // (latched، "mod!func,..."). export_hooks_info = تعديلات تانية (AV/EDR) للتشخيص.
  std::string export_hooks;
  int export_hooks_count = 0;
  int export_hooks_info = 0;
  // صفحات .text/exec في موديولات مجلد التطبيق مختلفة عن الملف على القرص
  // (latched بعد تأكيد في pass مرتين). "Medaad.exe:+0x1000,...".
  std::string text_mismatch;
  int text_mismatch_count = 0;
  std::string structural_diag;
  // 🩺 تفاصيل بلاغي export_hooks_info / text_mismatch (اسم الدالة، بايتات الذاكرة
  // والقرص، وجهة القفزة). بتتبعت للسيرفر في custom_keys مع البلاغ.
  std::string structural_detail;
};

// 🔒 [بند 2] مسح خفيف للذاكرة الخاصة القابلة للتنفيذ لوحده (VirtualQuery loop بس،
// من غير موديولات/hooks/threads). بيتنادى من timer سريع في Dart (~كل 0.5-1 ثانية)
// عشان يلقط نافذة RWX/exec مؤقتة بتعدّي من بين الفحوصات الدورية (٤–٧ ثواني).
// آمن يتنادى من أي thread.
struct ExecPrivateCounts {
  int exec_regions = 0;  // PAGE_EXECUTE / _READ / _READWRITE / _WRITECOPY (MEM_PRIVATE)
  int rwx_regions = 0;   // الـ RWX منهم بس
  int rwx_kb = 0;
};
ExecPrivateCounts QuickScanExecutablePrivate();

// [trusted_name_markers]: أجزاء أسماء (lowercase) لـ DLLs شرعية بتتحقن في كل
// العمليات (Steam overlay...). بتيجي من Dart (مصدر واحد: TamperGuard).
NativeCheckResult RunNativeChecks(
    const std::vector<std::string>& trusted_name_markers);

// 🔒 [تطوير ١] يتنادى *مرة واحدة بس*، في أول wWinMain() قبل أي حاجة تانية
// (قبل حتى إنشاء DartProject). بيسجّل كولباك جوّه ntdll هيفضل شغّال طول عمر
// العملية، فمفيش داعي نلغيه. `trusted_name_markers` ممكن تكون فاضية هنا
// (Dart لسه ما بدأش) — استخدم UpdateDllMonitorMarkers تحت لما تبقى القايمة
// الكاملة متاحة؛ لحد ما يحصل ده، أي حاجة برّه app_dir/win_dir بتتعتبر untrusted
// (تقرير بس افتراضيًا، راجع security_config.dart: dll_notify).
void RegisterDllLoadMonitor(const std::vector<std::string>& trusted_name_markers);

// 🔒 [تطوير ١] تحديث قايمة الماركرز الموثوقة بعد ما Dart يبدأ (TamperGuard
// هو المصدر الواحد). آمن يتنادى من أي وقت/thread. ما بيمسحش الموديولات اللي
// اتسجّلت untrusted قبل كده (دي لقطة تاريخية من أول الإقلاع، مش هدفها تتصفّر).
void UpdateDllMonitorMarkers(const std::vector<std::string>& trusted_name_markers);

// 🔒 [تطوير ٢] فحص العملية الأب. آمن يتنادى من أي thread وأي وقت؛ fail-open
// تمامًا (مفيش حكم إيجابي كاذب لو العملية الأب خلصت أو الـPID اتجدد).
struct ParentProcessInfo {
  std::string name;  // اسم الملف فقط (lowercase)، فاضي لو unknown
  std::string path;
  bool suspicious = false;  // من قايمة ضيقة (أدوات حقن فريدا بس)
  bool unknown = false;
  // 🔒 [allowlist] الأب مش explorer.exe الأصلي ولا نفس الـexe. بيتحسب مرة واحدة
  // (أول نداء ناجح، ويتخزّن) ويتخطى بناء Debug (_DEBUG) عشان المطوّر.
  bool not_allowed = false;
};
ParentProcessInfo GetParentProcessInfo();

// 🔒 [سياسة الثقة] بيحدد إزاي مجلد التطبيق بيتعامل معاه فحوصات "DLL غير موثوق"
// (untrusted_module / dll_notify / foreign_thread-image). بيتنادى مرة واحدة من
// main() بعد VerifyAppIntegrity:
//  • strict=true  : الملف الموثوق جوّه مجلد التطبيق هو *بس* اللي المسار النسبي
//    بتاعه في [verified_rel_paths] (قايمة المانيفست الموقّع). أي DLL تاني جنب
//    الـ exe (حتى لو اتزرع بعد الإقلاع) = غير موثوق، من غير عفو "موقّع".
//  • strict=false : مفيش مانيفست متحقق منه (بناء محلي / فحص فاشل) → السلوك
//    القديم (مجلد التطبيق كله موثوق) عشان ما نكسرش الطالب/المطوّر.
// لحد ما تتنادى، أي تحميل من مجلد التطبيق في كولباك الإشعار الفوري بيتأجّل
// (مش بيتحكم عليه) وبيتقيّم أول ما القايمة توصل.
void ConfigureAppDirTrust(bool strict,
                          const std::vector<std::wstring>& verified_rel_paths);

// 🔒 [تقوية فحص الـ hooks] بيشغّل thread المراقبة (مرة واحدة، من main() بعد
// الـ integrity). آمن يتنادى أكتر من مرة.
void StartHookWatchdog();

// 🔒 [تقوية الـ threads] بيتنادى من thread المراقبة البنيوي كل ~1-3.5 ثانية: بيدوّر على
// thread بدايته في MEM_PRIVATE ويعمله latch لو اتأكّد (راجع native_checks.cpp).
// آمن يتنادى من أي thread، ومتعدد المرات.
void PollForeignThreadLatch();

// 🔒 [فحص حاملي الـ handles] بيتنادى من thread المراقبة كل دورة، وبيعمل لقطة فعلية كل
// ~7-13 ثانية بس (rate-limit جوّاه). بيستنى أول RunNativeChecks عشان قايمة الثقة.
void PollHandleHolders();

// 🔒 callback بيتنادى (من أي thread) لحظة ما الـ latch يتسجّل فيه hook جديد
// (أول رصد، أو دالة حرجة جديدة). لازم يكون خفيف وغير blocking (بيعمل PostMessage
// بس). بيتسجّل من RegisterAppSecretChannel، وبينقل الخبر لـ Dart فورًا بدل ما
// ينتظر الفحص الدوري (٤–٧ ثواني).
void SetHookLatchNotifier(void (*notifier)());

// 🔒 [allowlist] بيقرا العملية الأب ويخزّنها. بيتنادى في أول wWinMain قبل أي
// حاجة (الأب ممكن يخلص بعد كده). آمن يتنادى أكتر من مرة.
void PrimeParentProcessInfo();

// 🔒 Dart بيبلّغ native هل فحص api_hook مفعّل للحجب من لوحة التحكم ولا مراقبة
// بس. بيتحكم في [HookGateAllowsSecret] تحت (الافتراضي false = مراقبة).
void SetHookEnforced(bool enforced);

// 🔒 بيتنادى قبل إرجاع x-app-secret لـ Dart: بيعمل فحص hooks فوري (بحد أدنى
// ~250ms بين فحصين) وبيسجّله في الـ latch. بيرجّع false (= امنع السر) فقط لو
// فيه hook مسجّل *و* api_hook مفعّل للحجب. في وضع المراقبة دايمًا true.
bool HookGateAllowsSecret();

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
