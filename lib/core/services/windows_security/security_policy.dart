// 🔒 [المرحلة 1 - بند 3] سياسة الأمان في مكان واحد: إيه اللي يتحظر فورًا، وإيه
// اللي نستنى نتأكد منه، وإيه اللي "تقارير فقط". كل الأرقام هنا قابلة للتعديل من
// غير ما تلمس منطق الفحص.
//
// التدريج:
//  • إشارات قوية (debugger / Frida / DLL غريب / VM): بتحجب فعلاً. الحجب بيتأخر
//    مدة عشوائية قصيرة (بدل رسالة فورية) عشان المهاجم ما يعرفش أنهي فحص حجبه.
//  • إشارات ضعيفة (اسم عملية / عنوان نافذة لأداة معروفة): بتتسجّل أول ما تظهر،
//    وما بتحجبش غير لو فضلت موجودة [weakConfirmScans] فحوصات ورا بعض، وبعدها
//    بتأخير عشوائي أطول.
//  • فحص صحة الفحوصات (check failure): تقارير فقط في الأول.
library;

class SecurityPolicy {
  SecurityPolicy._();

  /// 🧪 مفتاح الطوارئ/الاختبار: true = كل الفحوصات بتسجّل وتبلّغ بس ومفيش أي
  /// حجب (استخدمه في أسبوع المراقبة الأول لأي مرحلة جديدة). false = الوضع
  /// العادي.
  static const bool reportOnly = false;

  // ── إشارات قوية ──────────────────────────────────────────────────────────
  /// تأخير الحجب بعد اكتشاف إشارة قوية (ثواني، عشوائي بين الحدّين).
  static const int strongDelayMinSec = 3;
  static const int strongDelayMaxSec = 15;

  // ── إشارات ضعيفة ─────────────────────────────────────────────────────────
  /// عدد الفحوصات المتتالية اللي لازم الإشارة الضعيفة تتكرر فيها قبل الحجب
  /// (الفحص الدوري كل 4–7 ثواني، يعني 3 ≈ 12–21 ثانية على الأقل).
  static const int weakConfirmScans = 3;

  /// false = الإشارات الضعيفة تتسجّل وتتبلّغ بس ومابتحجبش أبدًا.
  static const bool weakSignalsEnforced = true;

  /// تأخير الحجب بعد تأكيد إشارة ضعيفة (ثواني، عشوائي بين الحدّين).
  static const int weakDelayMinSec = 20;
  static const int weakDelayMaxSec = 90;

  // ── صحة الفحوصات نفسها (fail-closed للإشارات القوية) ─────────────────────
  /// عدد مرات الفشل المتتالية (فحص دوري كل مرة) اللي نعتبرها تعطيل مشبوه.
  static const int checkFailureThreshold = 5;

  /// false (الافتراضي) = بنبلّغ بس. اقلبها true بعد ما تتأكد من التقارير إن
  /// مفيش أجهزة سليمة بتفشل فيها الفحوصات.
  static const bool checkFailureEnforced = true;

  // ── فحوصات native (المرحلة 2) ───────────────────────────────────────────
  /// true = إشارات VM الجديدة من الـ runner (CPUID لاسم الـ hypervisor + أسماء
  /// كروت الشاشة زي VMware SVGA / VirtualBox Graphics) بتحجب. false = بتتبلّغ بس
  /// (`vm` بـ enforced=false). مفيش "Microsoft Hv" عمدًا (WSL2/Core Isolation).
  static const bool nativeVmEnforced = true;

  // ── بصمة العتاد (المرحلة 2 - بند 10) ─────────────────────────────────────
  /// true = بنبعت `device_fp` (hashes فقط) جوّه deviceInfo مع تسجيل الدخول. ده
  /// بيانات إضافية فقط، ومعرّف الجهاز الحالي ما بيتغيّرش. اقفلها (false) لو
  /// السيرفر بيرفض أي مفتاح غير معروف في deviceInfo.
  static const bool sendDeviceFingerprint = true;

  // ── بروكسي الفيديو المحلي (بند 6) ────────────────────────────────────────
  /// true = البروكسي بيرفض (403) أي اتصال جاي من عملية غير عمليتنا.
  /// false (الافتراضي) = بيبلّغ بس (`proxy_foreign_caller`) من غير رفض. شغّله
  /// أسبوع تقارير، وطالما مفيش بلاغات على أجهزة سليمة، اقلبها true.
  /// (المشغّل libmpv بيشتغل جوّه نفس عمليتنا عبر media_kit، فالمفروض كل
  /// الاتصالات الشرعية PID بتاعها = PID بتاعنا.)
  static const bool proxyPidEnforced = true;

  /// true = الوصلة المحلية بين المشغّل والبروكسي بتتشفّر بـ TLS (ECDHE)، فالتقاط
  /// حزم loopback (Wireshark/Npcap) بيشوف بيانات مشفّرة. لو فشل تشغيل TLS
  /// بيرجع البروكسي تلقائيًا لـ HTTP. اقفلها (false) لو الفيديو وقف بعد التفعيل
  /// على جهاز معيّن (راجع startup.log: `[sec:proxy]`).
  static const bool proxyTls = true;

  // ── لوج تشخيصي مفصّل (مؤقت) ──────────────────────────────────────────────
  /// ⚠️ مؤقت: true = كل قرارات الأمان (نتيجة كل فحص، التقارير، الحجب بكوده،
  /// البروكسي، السلامة، التحصين) بتتكتب في %LOCALAPPDATA%\Medaad\startup.log
  /// حتى في نسخة الـ release. ده بيكشف تفاصيل داخلية على ديسك الطالب، فاقفله
  /// (false) قبل النسخة النهائية.
  static const bool verboseLog = true;

  /// ملخّص القيم الحالية للوج.
  static String describe() =>
      'reportOnly=$reportOnly strongDelay=$strongDelayMinSec-${strongDelayMaxSec}s '
      'weakConfirmScans=$weakConfirmScans weakEnforced=$weakSignalsEnforced '
      'weakDelay=$weakDelayMinSec-${weakDelayMaxSec}s '
      'checkFailure(threshold=$checkFailureThreshold,enforced=$checkFailureEnforced) '
      'nativeVmEnforced=$nativeVmEnforced sendDeviceFingerprint=$sendDeviceFingerprint '
      'proxyPidEnforced=$proxyPidEnforced proxyTls=$proxyTls';
}
