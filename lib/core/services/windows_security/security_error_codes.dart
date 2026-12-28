// 🪟 كل سبب حظر له كود شكله عادي جدًا (زي أي كود خطأ تقني بيتجاهله أي مستخدم
// عادي)، لكن مختلف ومميز بما يكفي إنك إنت تتعرف عليه فورًا من مجرد نظرة.
library;

enum SecurityBlockReason {
  virtualMachine,
  // 🔒 كشف الـ VM الـ native (CPUID + كارت الشاشة) — كود مستقل عن فحص SMBIOS
  // عشان تعرف أنهي فحص حجب من الكود اللي الطالب بيبلّغ بيه.
  virtualMachineNative,
  debugger,
  instrumentation,
  // 🔒 [الجزء 1] حماية منع التسجيل كانت شغالة وبعدين اتشالت من برّه.
  captureProtectionLost,
  // 🔒 [الجزء 2] أداة تحليل/اعتراض معروفة شغّالة على الجهاز (بالاسم أو بعنوان
  // النافذة) — مش بالضرورة محقونة جوّه عمليتنا، بس موجودة على الجهاز.
  knownTool,
  // 🔒 أداة "عالية الثقة" وقت طلب الفيديو (كود مستقل عن الإشارة الضعيفة).
  knownToolHighConfidence,
  // 🔒 [الجزء 2] DLL اتحمّل جوّه عمليتنا من مكان غير موثوق (مش مجلد التطبيق
  // ولا مجلد ويندوز) — حقن كود، سواء Frida أو أي أداة تانية.
  untrustedModule,
  // 🔒 [المرحلة 1 - بند 3] فحوصات الأمان نفسها اتعطّلت بشكل مشبوه (مثلاً قايمة
  // موديولات العملية رجعت فاضية عدة مرات ورا بعض — عملية حقيقية عمرها ما
  // بتبقى كده). بيتفعّل حسب إعداد check_failure من لوحة التحكم.
  checkFailure,
  // 🔒 [المرحلة 2 - ٢] hook على دالة أمان حساسة (NtQueryInformationProcess،
  // SetWindowDisplayAffinity...). بيتفعّل حسب إعداد api_hook من لوحة التحكم.
  apiHook,
  // 🔒 [المرحلة 2 - ٣] نمو غير طبيعي في مناطق الذاكرة RWX الخاصة (كود محقون).
  // بيتفعّل حسب إعداد code_injection من لوحة التحكم.
  codeInjection,
  // 🔒 [المرحلة 2 - ٦] ملف من ملفات التطبيق اتغيّر أو اتزرع جنبه DLL بعد التشغيل
  // (إعادة فحص السلامة قبل العمليات الحساسة).
  integrityFailed,
  // 🔒 التطبيق شغّال جوّه جلسة Remote Desktop (RDP / Hyper-V Enhanced Session /
  // Citrix). بيتفعّل حسب إعداد remote_session من لوحة التحكم.
  remoteSession,
  // 🔒 إدخال ماوس محقون (SendInput) متكرر وإحنا النافذة الأمامية — بصمة أدوات
  // التحكم عن بُعد (AnyDesk / TeamViewer ...). إشارة ضعيفة: بتحجب بس لو اتكررت.
  // بيتفعّل حسب إعداد remote_input من لوحة التحكم.
  injectedInput,
  // 🔒 [إضافة] thread بعنوان بداية (Win32 start address) برّه أي موديول محمّل
  // معروف — كود اتحقن بـ manual mapping بدل LoadLibrary (زي حقن Frida
  // الافتراضي على ويندوز)، فمش بيظهر في فحص الموديولات (untrustedModule/
  // instrumentation) ولا في فحص نمو RWX (لو الحقن حصل قبل أول فحص). إشارة
  // ضعيفة عمدًا: بتتفعّل حسب إعداد foreign_thread من لوحة التحكم (مراقبة فقط
  // افتراضيًا لحد ما تراجع التقارير وتفعّله — زي remote_input بالظبط).
  foreignThread,
  // 🔒 [تحسين الدقة - ٣] thread من ذاكرة MEM_PRIVATE (مش مربوطة بملف) اتأكد في
  // فحصين متتاليين + إشارة مستقلة تانية في نفس الفحص (موديول frida بالاسم / DLL
  // غير موثوق / نمو RWX بسيط). احتمال التصادم العرضي بين إشارتين مستقلتين ضعيف
  // جدًا، فبيتعامل كإشارة قوية (حجب لاصق). كود مستقل عشان تفرّقه عن foreignThread
  // الضعيفة، لكن بيتحكم فيه نفس مفتاح foreign_thread في لوحة التحكم.
  instrumentationConfirmed,
  // 🔒 [تطوير ١] زي untrustedModule بالظبط (DLL جوّه عمليتنا من مكان غير
  // موثوق)، لكن مصدر الاكتشاف مختلف: إشعار فوري (LdrRegisterDllNotification،
  // مسجّل من أول main()) بدل لقطة دورية. كود مستقل عشان تفرّق أنهي آلية
  // اكتشفت، لكن بيتفعّل/يتقفل بمفتاح مستقل بردو (dll_notify) من لوحة التحكم.
  // ⚠️ الفحص جوّه الكولباك مبسّط (مسار/اسم بس، بلا توقيع) — راجع native_checks.h.
  untrustedModuleFast,
  // 🔒 [تطوير ٢ - تحديث] العملية الأب اسمها مطابق *حرفيًا* لثنائيات فريدا نفسها
  // (frida.exe / frida-helper-32/64.exe / frida-server.exe / frida-portal.exe
  // — راجع IsSuspiciousParentName في native_checks.cpp). الطالب بيفتح التطبيق
  // من الـexe العادي (عن طريق explorer.exe أو أي launcher طبيعي)، فمفيش سبب
  // شرعي واحد يخلّي أب التطبيق عملية اسمها كده — نفس منطق
  // knownToolHighConfidence بالظبط. "الأب خلص/مقدرناش نوصله" (unknown) حالة
  // منفصلة تمامًا وعمرها ما بتدخل هنا (fail-open).
  suspiciousParent,
  // 🔒 [allowlist] أب العملية معروف (مش unknown) لكنه *مش* explorer.exe الأصلي
  // ولا نفس الـexe. الطالب العادي بيفتح التطبيق من الـexe / shortcut / pin to
  // start / pin to taskbar / pin to desktop، وكلهم بيعدّوا من explorer.exe —
  // فأي أب تاني (launcher / سكريبت / أداة spawn بأي اسم، حتى لو اتعمل rename)
  // بيتحجب. "الأب خلص/مقدرناش نوصله" عمره ما بيدخل هنا (fail-open).
  // بيتحكم فيه نفس مفتاح parent_process (قفله من اللوحة يقفل الاتنين، ومفيش id
  // جديد محتاج تعديل في الباك إند).
  unexpectedParent,
  // 🔒 [شاشة إضافية] أكتر من شاشة نشطة في نفس الوقت (HDMI / DisplayPort /
  // بروجكتر / شاشة لاسلكية أو افتراضية / وضع Duplicate). المسموح شاشة نشطة
  // واحدة بس (لابتوب بشاشته الداخلية، أو مكتبي بشاشة واحدة). مش لاصق: بيتفك
  // تلقائيًا (أو بزر «إعادة المحاولة») أول ما الشاشة الإضافية تتفصل. بيتحكم فيه
  // مفتاح extra_display من لوحة التحكم (راجع display_check.h في الـ runner).
  extraDisplay,
  // 🔒 [Second screen only] شاشة اللابتوب/All-in-One الداخلية موجودة بس مُطفأة،
  // والشاشة النشطة الوحيدة خارجية (HDMI / DP / لاسلكي). ده الالتفاف على
  // extraDisplay بإطفاء الشاشة الأصلية والشغل على الكابل بس. مكتبي عادي بشاشة
  // HDMI واحدة مالوش شاشة داخلية فمش بيتأثر. مش لاصق. بيتحكم فيه مفتاح
  // internal_display_off (مستقل عن extra_display عشان تقفله لوحده لو دوكات
  // شرعية ظهرت — غطاء اللابتوب المقفول على دوك بيطلع زيه).
  internalDisplayOff,
}

const Map<SecurityBlockReason, String> securityErrorCodes = {
  SecurityBlockReason.virtualMachine: '0xE1A3',
  SecurityBlockReason.virtualMachineNative: '0xE1A4',
  SecurityBlockReason.debugger: '0xE1A7',
  SecurityBlockReason.instrumentation: '0xE1AC',
  SecurityBlockReason.captureProtectionLost: '0xE1B2',
  SecurityBlockReason.knownTool: '0xE1B7',
  SecurityBlockReason.knownToolHighConfidence: '0xE1B8',
  SecurityBlockReason.untrustedModule: '0xE1BC',
  SecurityBlockReason.checkFailure: '0xE1C1',
  SecurityBlockReason.apiHook: '0xE1C6',
  SecurityBlockReason.codeInjection: '0xE1CB',
  SecurityBlockReason.integrityFailed: '0xE1D0',
  SecurityBlockReason.remoteSession: '0xE1D9',
  SecurityBlockReason.injectedInput: '0xE1DE',
  SecurityBlockReason.foreignThread: '0xE1E3',
  SecurityBlockReason.instrumentationConfirmed: '0xE1E8',
  SecurityBlockReason.untrustedModuleFast: '0xE1ED',
  SecurityBlockReason.suspiciousParent: '0xE1F2',
  SecurityBlockReason.unexpectedParent: '0xE1F7',
  SecurityBlockReason.extraDisplay: '0xE1FC',
  SecurityBlockReason.internalDisplayOff: '0xE201',
};

/// 🛡️ كل سبب حجب تابع لأنهي فحص في لوحة التحكم (security_config.dart).
/// (الـ ids مطابقة لصفحة «فحوصات أمان Windows» في الداشبورد.)
const Map<SecurityBlockReason, String> securityCheckIds = {
  SecurityBlockReason.virtualMachine: 'vm_dart',
  SecurityBlockReason.virtualMachineNative: 'vm_native',
  SecurityBlockReason.debugger: 'debugger',
  SecurityBlockReason.instrumentation: 'frida',
  SecurityBlockReason.captureProtectionLost: 'capture_protection',
  SecurityBlockReason.knownTool: 'known_tool',
  SecurityBlockReason.knownToolHighConfidence: 'known_tool_hc',
  SecurityBlockReason.untrustedModule: 'untrusted_module',
  SecurityBlockReason.checkFailure: 'check_failure',
  SecurityBlockReason.apiHook: 'api_hook',
  SecurityBlockReason.codeInjection: 'code_injection',
  SecurityBlockReason.integrityFailed: 'integrity_recheck',
  SecurityBlockReason.remoteSession: 'remote_session',
  SecurityBlockReason.injectedInput: 'remote_input',
  SecurityBlockReason.foreignThread: 'foreign_thread',
  // نفس مفتاح foreign_thread: قفله من اللوحة بيقفل الاتنين (مفيش id جديد محتاج
  // تعديل في الباك إند).
  SecurityBlockReason.instrumentationConfirmed: 'foreign_thread',
  SecurityBlockReason.untrustedModuleFast: 'dll_notify',
  SecurityBlockReason.suspiciousParent: 'parent_process',
  // نفس مفتاح parent_process: قفله من اللوحة بيفك الحجب اللاصق للاتنين.
  SecurityBlockReason.unexpectedParent: 'parent_process',
  SecurityBlockReason.extraDisplay: 'extra_display',
  SecurityBlockReason.internalDisplayOff: 'internal_display_off',
};
