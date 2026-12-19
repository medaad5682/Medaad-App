// 🪟 كل سبب حظر له كود شكله عادي جدًا (زي أي كود خطأ تقني بيتجاهله أي مستخدم
// عادي)، لكن مختلف ومميز بما يكفي إنك إنت تتعرف عليه فورًا من مجرد نظرة.
library;

enum SecurityBlockReason {
  virtualMachine,
  debugger,
  instrumentation,
  // 🔒 [الجزء 1] حماية منع التسجيل كانت شغالة وبعدين اتشالت من برّه.
  captureProtectionLost,
}

const Map<SecurityBlockReason, String> securityErrorCodes = {
  SecurityBlockReason.virtualMachine: '0xE1A3',
  SecurityBlockReason.debugger: '0xE1A7',
  SecurityBlockReason.instrumentation: '0xE1AC',
  SecurityBlockReason.captureProtectionLost: '0xE1B2',
};
