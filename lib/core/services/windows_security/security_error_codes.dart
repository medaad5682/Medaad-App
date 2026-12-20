// 🪟 كل سبب حظر له كود شكله عادي جدًا (زي أي كود خطأ تقني بيتجاهله أي مستخدم
// عادي)، لكن مختلف ومميز بما يكفي إنك إنت تتعرف عليه فورًا من مجرد نظرة.
library;

enum SecurityBlockReason {
  virtualMachine,
  debugger,
  instrumentation,
  // 🔒 [الجزء 1] حماية منع التسجيل كانت شغالة وبعدين اتشالت من برّه.
  captureProtectionLost,
  // 🔒 [الجزء 2] أداة تحليل/اعتراض معروفة شغّالة على الجهاز (بالاسم أو بعنوان
  // النافذة) — مش بالضرورة محقونة جوّه عمليتنا، بس موجودة على الجهاز.
  knownTool,
  // 🔒 [الجزء 2] DLL اتحمّل جوّه عمليتنا من مكان غير موثوق (مش مجلد التطبيق
  // ولا مجلد ويندوز) — حقن كود، سواء Frida أو أي أداة تانية.
  untrustedModule,
  // 🔒 [المرحلة 1 - بند 3] فحوصات الأمان نفسها اتعطّلت بشكل مشبوه (مثلاً قايمة
  // موديولات العملية رجعت فاضية عدة مرات ورا بعض — عملية حقيقية عمرها ما
  // بتبقى كده). بيتفعّل بس لو SecurityPolicy.checkFailureEnforced = true.
  checkFailure,
  // 🔒 [المرحلة 2 - ٢] hook على دالة أمان حساسة (NtQueryInformationProcess،
  // SetWindowDisplayAffinity...). بيتفعّل بس لو SecurityPolicy.apiHookEnforced.
  apiHook,
  // 🔒 [المرحلة 2 - ٣] نمو غير طبيعي في مناطق الذاكرة RWX الخاصة (كود محقون).
  // بيتفعّل بس لو SecurityPolicy.execMemoryEnforced.
  codeInjection,
  // 🔒 [المرحلة 2 - ٦] ملف من ملفات التطبيق اتغيّر أو اتزرع جنبه DLL بعد التشغيل
  // (إعادة فحص السلامة قبل العمليات الحساسة).
  integrityFailed,
}

const Map<SecurityBlockReason, String> securityErrorCodes = {
  SecurityBlockReason.virtualMachine: '0xE1A3',
  SecurityBlockReason.debugger: '0xE1A7',
  SecurityBlockReason.instrumentation: '0xE1AC',
  SecurityBlockReason.captureProtectionLost: '0xE1B2',
  SecurityBlockReason.knownTool: '0xE1B7',
  SecurityBlockReason.untrustedModule: '0xE1BC',
  SecurityBlockReason.checkFailure: '0xE1C1',
  SecurityBlockReason.apiHook: '0xE1C6',
  SecurityBlockReason.codeInjection: '0xE1CB',
  SecurityBlockReason.integrityFailed: '0xE1D0',
};
