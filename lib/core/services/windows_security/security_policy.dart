// 🔒 [المرحلة 1 - بند 3] سياسة الأمان في مكان واحد: إيه اللي يتحظر فورًا، وإيه
// اللي نستنى نتأكد منه، وإيه اللي "تقارير فقط". كل الأرقام هنا قابلة للتعديل من
// غير ما تلمس منطق الفحص.
//
// التدريج:
//  • إشارات قوية (debugger / Frida / DLL غريب / VM): بتحجب فعلاً. الحجب بيتأخر
//    مدة عشوائية قصيرة (بدل رسالة فورية) عشان المهاجم ما يعرفش أنهي فحص حجبه.
//  • إشارات ضعيفة (اسم عملية / عنوان نافذة لأداة معروفة): بتتسجّل أول ما تظهر،
//    وما بتحجبش غير لو اتكرّرت [weakWindowHits] مرات خلال [weakWindowMinutes]
//    دقايق (مش لازم ورا بعض)، وبعدها بتأخير عشوائي أطول.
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
  /// 🔒 [المرحلة 2 - ٤] نافذة منزلقة بدل "فحوصات متتالية": الإشارة الضعيفة
  /// بتتحجب لما تتسجّل [weakWindowHits] مرات (فحوصات مختلفة، مش لازم ورا بعض)
  /// خلال آخر [weakWindowMinutes] دقايق. فأداة بتتفتح وتتقفل بالتبادل ما بتهربش
  /// من العدّاد زي الأول (الفحص الدوري كل 4–7 ثواني، فـ 3 ≈ 10–20 ثانية ظهور).
  static const int weakWindowHits = 3;
  static const int weakWindowMinutes = 5;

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

  // ── تشديد المرحلة 2 ──────────────────────────────────────────────────────
  /// 🔒 [٥] true = الحجب القوي (debugger / Frida / DLL غير موثوق / hook / كود
  /// محقون / سلامة ملفات / تعطيل فحوصات) يفضل لحد إعادة تشغيل التطبيق، وزر
  /// "إعادة المحاولة" ما بيرفعوش. قبل كده فصل الـ debugger كان بيرفع الحجب.
  /// (VM / أداة معروفة / حماية التسجيل مش ثابتة: ممكن تتشال بإعادة المحاولة.)
  static const bool stickyStrongBlock = true;

  /// 🔒 [٢] كشف الـ hooks على دوال الأمان. false (الافتراضي) = تقارير فقط
  /// (`api_hook` بـ enforced=false). ⚠️ مضادات فيروسات/EDR كتير بتعمل hooks جوّه
  /// كل العمليات — شغّله أسبوع تقارير وبعدين اقلبها true لو مفيش بلاغات على
  /// أجهزة سليمة.
  static const bool apiHookEnforced = false;

  /// 🔒 [٣] كشف نمو مناطق ذاكرة RWX الخاصة (كود محقون/محمّل يدويًا). false
  /// (الافتراضي) = تقارير فقط (`code_injection`). التعريفات وlibmpv وWARP ممكن
  /// يحجزوا RWX بشكل شرعي، فالمقياس هو النمو عن أول فحص مش العدد المطلق.
  static const bool execMemoryEnforced = false;

  /// النمو (عدد مناطق RWX زيادة عن أول فحص) اللي بعده نعتبره مشبوه.
  static const int rwxGrowthThreshold = 8;

  /// 🔒 [٦] إعادة فحص سلامة الملفات (حجم/وقت + hash للمتغيّر) قبل العمليات دي.
  /// الحجب بيحصل بس لو الـ runner مبني بـ INTEGRITY_ENFORCE=1 (غير كده تقرير).
  static const Set<String> integrityRecheckOps = <String>{
    'video_url',
    'open_pdf',
  };

  /// 🔒 [٧] العمليات اللي بتحجب فورًا لو لقت أداة "عالية الثقة" شغّالة (بالاسم
  /// بس: x64dbg / Cheat Engine / mitmproxy...) من غير ما تستنى تأكيد الإشارة
  /// الضعيفة. false-positive نادر لأن الأسماء دي مش بتتستخدم في الدراسة العادية.
  static const Set<String> highConfidenceToolOps = <String>{'video_url'};

  // ── حماية صوت المحاضرة ───────────────────────────────────────────────────
  /// true = الصوت بيطلع بـ WASAPI Exclusive، فتسجيل الـ loopback العادي
  /// (OBS / Audacity) ما يلتقطهوش.
  static const bool exclusiveAudio = true;

  /// false = لو الجهاز رفض الوضع الحصري: شغّل بالوضع العادي (قابل للتسجيل)
  /// وابعت تقرير. true = امنع التشغيل واعرض رسالة للطالب.
  static const bool requireExclusiveAudio = false;

  /// true = امنع التشغيل لو جهاز الصوت الافتراضي كارت وهمي من القايمة دي.
  static const bool blockVirtualAudioDevices = true;
  static const List<String> virtualAudioMarkers = <String>[
    'vb-audio',
    'voicemeeter',
    'virtual audio cable',
    'virtual cable',
  ];

  // ── لوج تشخيصي مفصّل (مؤقت) ──────────────────────────────────────────────
  /// ⚠️ مؤقت: true = كل قرارات الأمان (نتيجة كل فحص، التقارير، الحجب بكوده،
  /// البروكسي، السلامة، التحصين) بتتكتب في %LOCALAPPDATA%\Medaad\startup.log
  /// حتى في نسخة الـ release. ده بيكشف تفاصيل داخلية على ديسك الطالب، فاقفله
  /// (false) قبل النسخة النهائية.
  static const bool verboseLog = true;

  /// ملخّص القيم الحالية للوج.
  static String describe() =>
      'reportOnly=$reportOnly strongDelay=$strongDelayMinSec-${strongDelayMaxSec}s '
      'weakWindow=$weakWindowHits/${weakWindowMinutes}min weakEnforced=$weakSignalsEnforced '
      'weakDelay=$weakDelayMinSec-${weakDelayMaxSec}s '
      'checkFailure(threshold=$checkFailureThreshold,enforced=$checkFailureEnforced) '
      'nativeVmEnforced=$nativeVmEnforced sendDeviceFingerprint=$sendDeviceFingerprint '
      'proxyPidEnforced=$proxyPidEnforced proxyTls=$proxyTls '
      'sticky=$stickyStrongBlock hookEnforced=$apiHookEnforced '
      'execMemEnforced=$execMemoryEnforced rwxGrowth=$rwxGrowthThreshold';
}
