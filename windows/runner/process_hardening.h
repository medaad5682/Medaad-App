#ifndef RUNNER_PROCESS_HARDENING_H_
#define RUNNER_PROCESS_HARDENING_H_

#include <string>

// 🔒 [المرحلة 2 - بند 8] تحصين العملية. بيتنادى مرة واحدة في أول wWinMain (قبل
// أي تحميل DLL بالاسم، وقبل الـ engine).
//
// كل إعداد له مفتاح تفعيل وقت البناء (الـ workflow بيمرّره من GitHub Variables،
// راجع runner/CMakeLists.txt):
//
//   HARDEN_DLL_DIRS          (افتراضي 1)  SetDefaultDllDirectories + SetDllDirectory("")
//                                          يمنع DLL hijacking من مجلد العمل/PATH.
//   HARDEN_IMAGE_LOAD        (افتراضي 1)  ProcessImageLoadPolicy: يمنع تحميل DLL من
//                                          مسار شبكة (UNC) أو من عملية low-integrity.
//   HARDEN_EXTENSION_POINTS  (افتراضي 1)  ProcessExtensionPointDisablePolicy: يمنع
//                                          الحقن عبر AppInit_DLLs وglobal hooks وLSP.
//                                          ⚠️ ممكن يأثر على IMEs القديمة وبعض أدوات
//                                          الوصول (screen readers) — جرّبه على أجهزة
//                                          متنوعة قبل ما تفعّله.
//   HARDEN_PROCESS_DACL      (افتراضي 1)  يقيّد صلاحيات فتح العملية: بيشيل
//                                          PROCESS_VM_READ/WRITE/OPERATION وCREATE_THREAD
//                                          من أدوات المستخدم العادي. ⚠️ أدوات بصلاحية
//                                          أدمن + SeDebugPrivilege بتتجاوزه. وممكن
//                                          يكسر أي مكوّن بيفتح العملية بالـ PID.
//
// عمدًا: مفيش MicrosoftSignedOnly (libmpv والتطبيق نفسه مش موقّعين من MS).
//
// أي إعداد يفشل بيتسجّل ويتجاهل (التطبيق يكمّل)؛ مفيش حاجة هنا بتوقّف التشغيل.

#ifndef HARDEN_DLL_DIRS
#define HARDEN_DLL_DIRS 1
#endif
#ifndef HARDEN_IMAGE_LOAD
#define HARDEN_IMAGE_LOAD 1
#endif
#ifndef HARDEN_EXTENSION_POINTS
#define HARDEN_EXTENSION_POINTS 1
#endif
#ifndef HARDEN_PROCESS_DACL
#define HARDEN_PROCESS_DACL 1
#endif

// 🧪 [تجربة - مرحلة ٣ من الخطة] ProhibitDynamicCode (ACG): العملية ما تقدرش تحجز/تحوّل
// ذاكرة لتنفيذية، فحقن Frida (اللي محتاج ذاكرة تنفيذية جوّه العملية) بيفشل بدل ما
// يتكشف. ⚠️ **افتراضي 0 ومش للإنتاج قبل اختبار بناء منفصل**: غالبًا هيكسر محرك
// Flutter (تحميل app.so الـAOT بيحتاج ذاكرة تنفيذية) وتعريفات الـGPU/WARP وlibmpv/
// الـhardware decode. جرّبه بس في build تجريبي: فيديو + PDF + كروت NVIDIA/AMD/Intel.
// لو التطبيق مقفلش: سيبه 0 وكمّل بالكشف.
#ifndef HARDEN_DYNAMIC_CODE
#define HARDEN_DYNAMIC_CODE 0
#endif

// بيطبّق الإعدادات ويرجّع ملخّص نصّي قصير (للـ startup.log ولبلاغ Dart)، مثل:
//   "dll=ok img=ok ext=off dacl=off"
// القيم: ok / off (مش مفعّل في البناء) / fail:<GetLastError>
std::string ApplyProcessHardening();

// آخر ملخّص (للـ MethodChannel).
const std::string& LastHardeningSummary();

#endif  // RUNNER_PROCESS_HARDENING_H_
