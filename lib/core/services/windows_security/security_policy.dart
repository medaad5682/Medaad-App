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
//  • كل مفاتيح التفعيل/التقارير لكل فحص بتيجي من السيرفر (security_config.dart).
library;

class SecurityPolicy {
  SecurityPolicy._();

  // 🛡️ المفاتيح اللي بتحدد "يحجب ولا لأ" و"يبلّغ ولا لأ" لكل فحص (وكمان وضع
  // المراقبة الشامل reportOnly) اتنقلت للوحة التحكم: صفحة «فحوصات أمان Windows»
  // في الداشبورد، والتطبيق بيسأل عنها السيرفر في كل فتحة
  // (security_config.dart). الافتراضي لو السيرفر مردّش: كله مفعّل. هنا فضلت
  // الأرقام والعتبات بس.

  // ── إشارات قوية ──────────────────────────────────────────────────────────
  /// تأخير الحجب بعد اكتشاف إشارة قوية (ثواني، عشوائي بين الحدّين).
  static const int strongDelayMinSec = 3;
  static const int strongDelayMaxSec = 15;

  /// 🔒 true = الفحوصات القوية اللي false-positive فيها شبه معدوم (راجع
  /// [SecurityMonitor._immediateReasons]: debugger + اسم موديول frida) بتحجب
  /// **فورًا** وقت الاكتشاف في الفحص الدوري كمان، من غير التأخير العشوائي
  /// [strongDelayMinSec]–[strongDelayMaxSec]. (التأخير ده كان مقصود لمنع المهاجم
  /// من ربط لحظة الحجب بالفحص — فالتنازل عنه هنا اختيار صريح لصالح السرعة.)
  /// كمان: api_hook (دوال kCritical) + الأب غير المسموح (allowlist) بقوا فوريين
  /// بقرار صريح (راجع _immediateReasons). كمان: thread بدايته private ومؤكَّد
  /// (المسار المنفرد، detail بيبدأ بـ `private_start_thread`) بقى فوري، مربوط بـ
  /// [privateStartThreadStandaloneBlock]. باقي القوية (RWX / DLL غير موثوق /
  /// VM ...) لسه بتتأخر.
  static const bool immediateBlockNearZeroFp = true;

  // ── إشارات ضعيفة ─────────────────────────────────────────────────────────
  /// 🔒 [المرحلة 2 - ٤] نافذة منزلقة بدل "فحوصات متتالية": الإشارة الضعيفة
  /// بتتحجب لما تتسجّل [weakWindowHits] مرات (فحوصات مختلفة، مش لازم ورا بعض)
  /// خلال آخر [weakWindowMinutes] دقايق. فأداة بتتفتح وتتقفل بالتبادل ما بتهربش
  /// من العدّاد زي الأول (الفحص الدوري كل 4–7 ثواني، فـ 3 ≈ 10–20 ثانية ظهور).
  static const int weakWindowHits = 3;
  static const int weakWindowMinutes = 5;

  /// تأخير الحجب بعد تأكيد إشارة ضعيفة (ثواني، عشوائي بين الحدّين).
  static const int weakDelayMinSec = 20;
  static const int weakDelayMaxSec = 90;

  // ── التحكم عن بُعد (الإدخال المحقون) ─────────────────────────────────────
  /// نافذة عدّ الإدخال المحقون (ملّي ثانية) في الـ runner.
  static const int injectedWindowMs = 60000;

  /// عدد ضغطات/عجلة الماوس المحقونة (وإحنا النافذة الأمامية) خلال النافذة اللي
  /// نعتبرها مشبوهة. كل فحص دوري يعدّ كإشارة ضعيفة واحدة، والحجب (لو الفحص مفعّل)
  /// بيحتاج [weakWindowHits] إشارات خلال [weakWindowMinutes] دقايق، يعني الإدخال
  /// المحقون لازم يستمر، مش مجرد ضغطتين عابرتين.
  static const int injectedClicksThreshold = 6;

  // ── صحة الفحوصات نفسها (fail-closed للإشارات القوية) ─────────────────────
  /// عدد مرات الفشل المتتالية (فحص دوري كل مرة) اللي نعتبرها تعطيل مشبوه.
  static const int checkFailureThreshold = 5;

  // ── تشديد المرحلة 2 ──────────────────────────────────────────────────────
  /// 🔒 [٥] true = الحجب القوي (debugger / Frida / DLL غير موثوق / hook / كود
  /// محقون / سلامة ملفات / تعطيل فحوصات) يفضل لحد إعادة تشغيل التطبيق، وزر
  /// "إعادة المحاولة" ما بيرفعوش. قبل كده فصل الـ debugger كان بيرفع الحجب.
  /// (VM / أداة معروفة / حماية التسجيل مش ثابتة: ممكن تتشال بإعادة المحاولة.)
  static const bool stickyStrongBlock = true;

  /// 🔒 [٣] نمو مناطق ذاكرة RWX الخاصة (كود محقون/محمّل يدويًا): التعريفات
  /// وlibmpv وWARP ممكن يحجزوا RWX بشكل شرعي، فالمقياس هو النمو عن أول فحص مش
  /// العدد المطلق. النمو (عدد مناطق RWX زيادة عن أول فحص) اللي بعده نعتبره
  /// مشبوه. (التفعيل والحجب من لوحة التحكم: code_injection.)
  static const int rwxGrowthThreshold = 8;

  /// 🔒 [بند 2] نمو مناطق الذاكرة الخاصة *القابلة للتنفيذ* (exec = RX + RWX) عن
  /// أول فحص. مستقل عن [rwxGrowthThreshold] لأن Frida الحديث بيخصص ذاكرته
  /// W^X-compliant (يحجز RW، يكتب الكود، وبعدين يحوّلها RX) فبيعدّي من حساب RWX.
  ///
  /// ⚠️ الرقم ده (80، كان 40 وارتفع مبدئيًا) **placeholder** مش مقاس من استخدام حقيقي. التطبيق بيستخدم
  /// MediaKit/libmpv بتسريع هاردوير (وفتح PDF)، وده ممكن يخصص exec-private
  /// شرعي ويعدّي أي رقم متخمَّن. راجع سطور `xmem` (PEAK) في
  /// startup.log لمعايرتها من تشغيل عادي؛ الحجب بيتحكم فيه [execGrowthEnforced].
  static const int execGrowthThreshold = 80;

  /// 🔒 [بند 2] true (مفعّل افتراضيًا بقرارك) = نمو exec فوق [execGrowthThreshold]
  /// بيحجب حسب مفتاح code_injection. ⚠️ العتبة رقم مبدئي لسه ما اتعايرش من تشغيل
  /// فيديو/PDF حقيقي (MediaKit/libmpv ممكن يخصص exec-private شرعي)؛ لو ظهر false
  /// positive: ارفع العتبة، أو حوّل ده false (تقرير فقط: event=exec_growth).
  static const bool execGrowthEnforced = true;

  /// 🔒 [بند 2] فترة الـ timer السريع (ملّي ثانية) اللي بينادي مسح exec الخفيف
  /// (VirtualQuery loop بس) بعيد عن الفحص الدوري التقيل (٤–٧ ثواني). بيتضاف عليها
  /// jitter عشوائي [execFastScanJitterMs] عشان ما يبقاش نمط توقيت ثابت.
  static const int execFastScanIntervalMs = 600;
  static const int execFastScanJitterMs = 300;

  /// 🔒 [بند 3] true (القيمة الحالية، مفعّلة بقرارك) = عيّنة RIP/EIP الحيّة المؤكَّدة
  /// (thread عنوان بدايته شرعي لكن بينفّذ من ذاكرة private) بتتحوّل لـ foreign
  /// thread مؤكَّد وبتدخل في مسار الحجب *كإشارة ضعيفة فقط*: بتتعدّ، أو بتتحوّل لـ
  /// instrumentation_confirmed لو معاها إشارة مستقلة من فئة تانية. عمرها ما
  /// بتحجب لوحدها (عكس [privateStartThreadStandaloneBlock]) لأنها أكتر عرضة
  /// للـ false positive. false = تقرير فقط (live_rip / live_rip_unconfirmed).
  ///
  /// ⚠️ لسه ما اتجرّبش على أجهزة حقيقية (لو ظهر false positive حوّله false = تقرير فقط، event=live_rip): كود Dart
  /// الـAOT وتعريفات الجرافيكس (WARP JIT) بينفّذوا من ذاكرة private بشكل شرعي،
  /// والفحص مقصور على threads بدايتها في ntdll/kernel32/kernelbase عشان نتفادى ده،
  /// لكن ده لسه ما اتجرّبش على أجهزة الطلبة.
  static const bool liveRipEnforced = true;

  /// 🔒 true = أي إشارة ضعيفة (foreign_thread / known_tool / remote_input) تتلقط
  /// وقت فحص [SecurityMonitor.guard] قبل عملية حساسة (دخول، فيديو، PDF، امتحان)
  /// بتحجب فورًا من غير عدّ [weakWindowHits]. الحجب ده غير لاصق: زر "إعادة
  /// المحاولة" بيعيد الفحص ويرفعه لو الإشارة اختفت. الفحص الدوري في الخلفية لسه
  /// بيستنى العدّ (عشان طالب في نص محاضرة ما يتقطعش على إشارة لحظية).
  /// الفحص المقفول/المراقبة فقط من لوحة التحكم بيفضل ما بيحجبش (تقرير بس).
  static const bool weakImmediateOnSensitiveOp = true;

  /// 🔒 [تحسين الدقة - ٢] تأكيد الـthread الغريب: نفس العنوان بالظبط لازم يتسجّل
  /// في فحصين متتاليين (من غير فحص نظيف بينهم) الفارق بينهم على الأقل المدة دي
  /// (ملّي ثانية) قبل ما يتعامل كإشارة حقيقية. بيفلتر الـ race العابر (thread
  /// بيتقفل وإحنا بنقرأه، أو فحص دوري + فحص [guard] ورا بعض في نفس اللحظة)،
  /// والفحص الدوري كل 4–7 ثواني فالتأكيد بياخد فحص واحد زيادة بس.
  static const int foreignThreadConfirmMinGapMs = 3000;

  /// 🔒 [شاشة إضافية] الفاصل الأدنى (ملّي ثانية) بين لقطتين متتاليتين بتشوفوا أكتر
  /// من شاشة نشطة قبل ما نعتبرها حقيقية. بيفلتر الحالات العابرة (دوك بيتوصّل،
  /// تغيير دقة، إغلاق/فتح غطاء اللابتوب، استيقاظ من النوم). الفحص الدوري كل 4–7
  /// ثواني، فالتأكيد بياخد لقطة واحدة زيادة.
  static const int extraDisplayConfirmMinGapMs = 3000;

  /// 🔒 [شاشة إضافية] في عملية حساسة (فيديو / PDF / امتحان / دخول): بنعيد الفحص مرة
  /// واحدة بعد المدة دي (ملّي ثانية) قبل الحجب، بدل لقطة واحدة. بيحصل بس لو أصلًا
  /// فيه أكتر من شاشة، فمفيش أي تأخير على الطالب بشاشة واحدة.
  static const int extraDisplayGuardRecheckMs = 1200;

  /// 🔒 true = thread *عنوان بدايته المسجّل* في ذاكرة MEM_PRIVATE برّه كل الموديولات
  /// ومؤكَّد في فحصين متتاليين = حجب قوي لاصق لوحده (instrumentation_confirmed)،
  /// من غير ما يستنى إشارة تانية. ده توقيع manual mapping / shellcode الصريح، وتطبيق
  /// عادي بيبدأ threads في ذاكرة private نادر جدًا (بعض منتجات الـ AV/overlay ممكن
  /// تعمل كده، فلو ظهر false positive أقفل/حوّل مفتاح foreign_thread من اللوحة، أو
  /// خلّي الثابت ده false فيرجع زي الأول). عيّنة RIP الحيّة مش داخلة هنا (راجع
  /// [liveRipEnforced]). الـ thread اللي native عمله latch (foreignThreadLatched)
  /// بيتأكد فورًا من غير ما يستنى [foreignThreadConfirmMinGapMs].
  /// false = الـ thread الـ private بيفضل يحتاج إشارة مدعِّمة.
  static const bool privateStartThreadStandaloneBlock = true;

  /// 🔒 [تحسين الدقة - ٣] نمو RWX "بسيط" (تحت [rwxGrowthThreshold]) بيعدّ كإشارة
  /// مدعِّمة مع الـthread الغريب. لوحده ما بيحجبش (العتبة الأصلية لسه 8)؛ بس مع
  /// thread من ذاكرة MEM_PRIVATE مؤكَّد بيتحوّل الاتنين لـ instrumentation_confirmed.
  static const int rwxCorroborationGrowth = 2;

  /// 🔒 [شبكة أمان - threads في MEM_MAPPED تنفيذية] Frida بتبدأ 5 threads (gmain /
  /// gdbus / gum-js-loop ...) من نفس العنوان جوّه منطقة MEM_MAPPED تنفيذية (~27MB)
  /// وبتفضل حيّة طول الجلسة، و`FindPrivateStartThread` القديمة كانت بتشوف MEM_PRIVATE
  /// بس. native دلوقتي بيعمل لها latch *منفصل* (NativeCheckResult.mappedLatchedThread)
  /// ومش بيخلطها بالـ private، فمبترثش الحجب المنفرد.
  /// true (مفعّل افتراضيًا بطلبك) = بتتعدّ كفئة threads (مؤيّد، مش حاجب لوحده أبدًا) مع
  /// أي فئة مستقلة تانية (env / memory / code_mod) = instrumentation_confirmed. مفتاح
  /// اللوحة: foreign_thread. false = مراقبة فقط: بتظهر في dry-run
  /// (`WOULD BLOCK (report-only)`) وبتتبلّغ event=mapped_latched_thread بـ enforced=false.
  /// ⚠️ لسه ما اتجرّبتش على أجهزة فيها WARP وAV/overlay (ممكن يحجزوا MAPPED تنفيذية).
  /// لو ظهر false positive: حوّلها false، أو حوّل foreign_thread «مراقبة فقط» من اللوحة.
  static const bool mappedLatchedThreadEnforced = true;

  /// 🔒 [بصمة مجموعة DLLs] true = لو 3 من (lz32 / cabinet / wininet / winhttp) اتحمّلوا
  /// خلال ثانية واحدة (native: NativeCheckResult.dllGroupHit) تتعدّ كإشارة في فئة env
  /// (مؤيّد ضعيف: لازم فئة مستقلة تانية معاها، عمرها ما بتحجب لوحدها). false = تقرير
  /// فقط. بتتغير بين إصدارات Frida، وبعض مكونات ويندوز/AV ممكن تحمّل WININET شرعيًا.
  static const bool dllGroupCorroborates = true;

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
  /// أسماء أجهزة الصوت الوهمية اللي بتتمنع (التفعيل من لوحة التحكم: virtual_audio).
  static const List<String> virtualAudioMarkers = <String>[
    'vb-audio',
    'voicemeeter',
    'virtual audio cable',
    'virtual cable',
  ];

  // ── [المرحلتين ٢ و٣ من خطة الحماية] تجميع الإشارات على فئات مستقلة ─────────
  /// 🔒 الإشارات بتتصنّف لفئات مستقلة: memory (ذاكرة تنفيذية غير مربوطة بملف،
  /// PE في ذاكرة مش image، نمو RWX/exec) / threads (thread غريب مؤكَّد، RIP حي) /
  /// code_mod (hook على export، IAT، تعديل .text) / env (debugger flags، الأب غير
  /// المسموح، أسماء threads/pipes). فئتين مختلفتين أو أكتر في نفس الفحص = حجب
  /// قوي لاصق (instrumentation_confirmed). إشارة فئة واحدة لوحدها = تتسجّل وتتبلّغ بس.
  static const int minIndependentCategories = 2;

  /// 🔒 false (حسب الخطة) = `debugger(flags)` مؤيّد بس مش حاجب لوحده. باقي إشارات
  /// الـdebugger (peb/present/remote/port/object) لسه بتحجب لوحدها زي الأول.
  /// ⚠️ ده بيخفّف حجب كان بيحصل لوحده قبل كده: لو عايز ترجّعه خلّيه true.
  static const bool debuggerFlagsStandaloneBlock = false;

  /// 🔒 false (حسب الخطة) = الأب «غير المسموح» (مش explorer.exe) مؤيّد بس، مش حاجب
  /// لوحده (cmd/PowerShell/Terminal/launchers شرعية = مساحة false positive). الأب
  /// «المشبوه» بالاسم (ثنائيات فريدا) لسه بيحجب زي الأول.
  /// ⚠️ بيخفّف حجب كان بيحصل لوحده قبل كده: لو عايز ترجّعه خلّيه true.
  static const bool parentNotAllowedStandaloneBlock = false;

  /// 🔒 نبض thread المراقبة البنيوي: لو العدّاد فضل ثابت المدة دي (ثواني) يبقى المراقب
  /// اتعطّل/اتوقّف (fail-closed، بيتحجب حسب مفتاح structural_watchdog). النبض
  /// بيزيد كل ~١–٣٫5 ثانية، فالمدة لازم تبقى أطول من كده بكتير.
  static const int structuralStallSeconds = 12;

  /// مهلة (فحوصات) بعد بدء التشغيل قبل ما نعتبر المراقب «مش شغّال» مشكلة.
  static const int structuralInactiveGraceScans = 2;

  // ── لوج تشخيصي مفصّل (مقفول للإطلاق) ─────────────────────────────────────
  /// 🔒 [إطلاق محدود] false = مفيش كتابة لتفاصيل قرارات الأمان على ديسك
  /// الطالب. لو احتجت نسخة تشخيصية تاني، ابنِها بـ:
  ///   flutter build windows --release --dart-define=STARTUP_LOG=true
  /// (ده بيشغّل لوج Dart بس — راجع main.cpp لو محتاج لوج الـ native كمان،
  /// اللي بقى مقفول في بناء release/profile عن طريق NDEBUG).
  static const bool verboseLog =
      bool.fromEnvironment('STARTUP_LOG', defaultValue: false);

  /// ملخّص القيم الحالية للوج (الأرقام والعتبات بس — مفاتيح التفعيل والتقارير
  /// بتتسجّل من SecurityConfig.describe()).
  static String describe() =>
      'strongDelay=$strongDelayMinSec-${strongDelayMaxSec}s '
      'weakWindow=$weakWindowHits/${weakWindowMinutes}min '
      'weakDelay=$weakDelayMinSec-${weakDelayMaxSec}s '
      'checkFailureThreshold=$checkFailureThreshold '
      'injected=$injectedClicksThreshold/${injectedWindowMs ~/ 1000}s '
      'sticky=$stickyStrongBlock rwxGrowth=$rwxGrowthThreshold '
      'execGrowth=$execGrowthThreshold(enforced=$execGrowthEnforced) '
      'liveRipEnforced=$liveRipEnforced '
      'execFastScan=$execFastScanIntervalMs+${execFastScanJitterMs}ms '
      'ftConfirmGap=${foreignThreadConfirmMinGapMs}ms rwxCorroborate=$rwxCorroborationGrowth '
      'weakImmediateOnOp=$weakImmediateOnSensitiveOp '
      'immediateNearZeroFp=$immediateBlockNearZeroFp '
      'minCategories=$minIndependentCategories '
      'dbgFlagsAlone=$debuggerFlagsStandaloneBlock '
      'parentNotAllowedAlone=$parentNotAllowedStandaloneBlock '
      'privateStartAlone=$privateStartThreadStandaloneBlock '
      'mappedLatchEnforced=$mappedLatchedThreadEnforced '
      'dllGroupCorroborates=$dllGroupCorroborates';
}
