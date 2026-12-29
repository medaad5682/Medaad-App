// 🪟 المنسّق المركزي لفحوصات VM/debugger/Frida/أدوات التحليل: فحص فوري عند
// البدء + فحص دوري (كل 4–7 ثواني) طول عمر التطبيق + فحص فوري قبل العمليات
// الحساسة ([guard]). عند أي اكتشاف: تقرير للسيرفر ([SecurityReporter]) + رفع
// حالة الحظر، اللي شاشة SecurityBlockOverlay بتستمع لها وتظهر نفس شكل "خطأ في
// الاتصال" المستخدم في باقي التطبيق.
//
// 🔒 [المرحلة 1] السياسة (راجع security_policy.dart):
//  • بند 2: [guard] بيفحص فورًا قبل: تسجيل الدخول، طلب رابط الفيديو، فتح PDF،
//    بدء الامتحان. لو الفحص فشل، العملية ما بتكمّلش.
//  • بند 3: إشارات قوية = حجب (بتأخير عشوائي قصير). إشارات ضعيفة = تسجيل أول
//    مرة، وحجب بس لو فضلت موجودة عدة فحوصات (بتأخير أطول).
//  • بند 4: كل اكتشاف بيتبلّغ عنه (كود الحدث + اسم الأداة/الـ DLL فقط).
library;

import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'native_security.dart';
import 'security_config.dart';
import 'security_error_codes.dart';
import 'security_log.dart';
import 'security_policy.dart';
import 'security_reporter.dart';
import 'tamper_guard.dart';
import 'vm_fingerprint.dart';
import 'win32_bindings.dart';

/// 🔒 نوع مخالفة الشاشات: أكتر من شاشة نشطة (extra) أو الشاشة الداخلية مُطفأة
/// والشغل على الكابل بس (internalOff = Second screen only).
enum _DisplayViolation { none, extra, internalOff }

/// نتيجة اكتشاف واحد: السبب اللي بيظهر ككود، واسم الحدث/التفصيلة للتقارير.
class _Detection {
  const _Detection(this.reason, this.event, this.detail,
      {required this.strong, required this.checkId});
  final SecurityBlockReason reason;
  final String event;
  final String? detail;
  final bool strong;

  /// 🛡️ الفحص التابع له الاكتشاف في لوحة التحكم (security_config.dart).
  final String checkId;
}

/// 🔒 [تحسين الدقة] لقطة الـthread الغريب بعد تصنيف مصدر الذاكرة (native) وتتبّع
/// التأكيد (Dart). راجع [SecurityMonitor._trackForeignThread].
class _ForeignThread {
  const _ForeignThread({
    required this.signal,
    required this.kind,
    required this.path,
    required this.confirmed,
    this.fromLiveRip = false,
  });

  /// `thread:<hex>:<kind>` زي ما جت من الـ runner.
  final String signal;

  /// `private` (MEM_PRIVATE) / `image` / `mapped` / `unknown`.
  final String kind;

  /// مسار الملف لو `image` (بيتعقّم في [SecurityReporter.report]).
  final String path;

  /// نفس العنوان اتشاف في فحصين متتاليين بينهم [SecurityPolicy.foreignThreadConfirmMinGapMs] على الأقل.
  final bool confirmed;

  /// true = الإشارة جاية من عيّنة RIP الحيّة (thread بدايته شرعية)، false = من
  /// عنوان البداية المسجّل. الأولى أضعف (JIT/تعريفات GPU ممكن تنفّذ من private).
  final bool fromLiveRip;

  /// MEM_PRIVATE = توقيع manual mapping الحقيقي (الوحيد اللي بيتصعّد للدمج).
  bool get isPrivate => kind == 'private';

  /// thread *بدايته المسجّلة* في MEM_PRIVATE (مش عيّنة RIP): أقوى إشارة thread عندنا.
  bool get isPrivateStart => isPrivate && !fromLiveRip;

  String get detail => path.isEmpty ? signal : '$signal @ $path';
}

class SecurityMonitor {
  SecurityMonitor._();
  static final SecurityMonitor instance = SecurityMonitor._();

  // 🔒 [الجزء 2] بدل فترة ثابتة (نمط سهل التوقّع/التفادي)، الفحص الدوري بقى كل
  // مدة عشوائية بين 4 و7 ثواني.
  static const _minInterval = Duration(seconds: 4);
  static const _maxJitterMs = 3000;
  static final Random _rng = Random();

  static const MethodChannel _nativeChannel =
      MethodChannel('medaad/windows_security');

  final ValueNotifier<SecurityBlockReason?> blocked =
      ValueNotifier<SecurityBlockReason?>(null);

  Timer? _timer;
  Future<void>? _inflight;

  /// 🔒 [الجزء 1] عدد مرات الفحص المتتالية اللي طلعت فيها حماية منع التسجيل
  /// مفقودة. بنستنى مرتين ورا بعض قبل الحظر عشان لحظة عابرة (مثلاً النافذة
  /// بتتعمل من جديد) متحظرش طالب بريء.
  int _captureLostStreak = 0;

  /// 🔒 [شاشات] أول وقت اتشافت فيه مخالفة (أكتر من شاشة، أو Second screen only)
  /// ونوعها — للتأكيد في لقطتين متتاليتين. null = آخر لقطة نضيفة (أو مفيش حكم).
  DateTime? _displayFirstSeen;
  _DisplayViolation? _displayKindSeen;
  String? _lastDisplaySummary;

  /// 🔒 [المرحلة 2 - ٤] أوقات تسجيل كل إشارة ضعيفة (نافذة منزلقة). الإشارة بتتحجب
  /// لما تتكرر [SecurityPolicy.weakWindowHits] مرات خلال
  /// [SecurityPolicy.weakWindowMinutes] دقايق — مش لازم ورا بعض، وفحص نظيف ما
  /// بيصفّرهاش (بتنتهي بالوقت بس).
  final Map<SecurityBlockReason, List<DateTime>> _weakHits =
      <SecurityBlockReason, List<DateTime>>{};

  /// 🔒 [المرحلة 2 - ٥] الحجب القوي اللاصق: بيفضل لحد إعادة تشغيل التطبيق.
  SecurityBlockReason? _sticky;

  /// أسباب الحجب اللي معناها تلاعب جوّه العملية نفسها (مش حالة بيئة ممكن تتغيّر).
  static const Set<SecurityBlockReason> _stickyReasons = <SecurityBlockReason>{
    SecurityBlockReason.debugger,
    SecurityBlockReason.instrumentation,
    SecurityBlockReason.untrustedModule,
    SecurityBlockReason.checkFailure,
    SecurityBlockReason.apiHook,
    SecurityBlockReason.codeInjection,
    SecurityBlockReason.integrityFailed,
    SecurityBlockReason.instrumentationConfirmed,
    // 🔒 [تطوير ١] نفس تصنيف untrustedModule (تلاعب جوّه العملية نفسها، مش
    // حالة بيئة ممكن تتغيّر من غير إعادة تشغيل).
    SecurityBlockReason.untrustedModuleFast,
    // 🔒 [تطوير ٢ - تحديث] اسم ثابت لثنائي فريدا — حالة العملية نفسها، مش بيئة.
    SecurityBlockReason.suspiciousParent,
    // 🔒 [allowlist] مين شغّل العملية حقيقة ثابتة طول عمرها (مش بيئة بتتغيّر).
    SecurityBlockReason.unexpectedParent,
  };

  /// 🔒 أسباب الحجب القوية اللي false-positive فيها شبه معدوم، فبتحجب فورًا حتى
  /// في الفحص الدوري (راجع [SecurityPolicy.immediateBlockNearZeroFp]). مقصود إنها
  /// قايمة ضيقة: اللي معتمد على قايمة استثناءات لسه مش مجرّبة ميدانيًا (DLL غير
  /// موثوق) أو على عتبات (RWX) أو سياسة (VM / Remote Desktop) مش هنا.
  static const Set<SecurityBlockReason> _immediateReasons = <SecurityBlockReason>{
    SecurityBlockReason.debugger,
    SecurityBlockReason.instrumentation,
    // 🔒 [تطوير ٢ - تحديث] مطابقة اسم حرفية لثنائيات فريدا بس (مفيش سبب شرعي
    // يخلّي أب عملية طالب عادي يبقى اسمه كده) — نفس درجة الثقة في
    // instrumentation (مطابقة اسم موديول frida) بالظبط، فمعاملتها زيها هنا.
    SecurityBlockReason.suspiciousParent,
    // 🔒 [قرار صريح] hook على دالة حرجة (kCritical بس) = حجب فوري من أول رصد
    // (kHookLatchConfirmations = 1)، من غير التأخير العشوائي. ⚠️ الحجب لاصق، فأي
    // false positive (مضاد فيروسات بيعمل hook على دالة حرجة) بيكلّف الجلسة كلها —
    // راقب تقارير event=api_hook، ومفتاح api_hook في اللوحة هو الـkill switch.
    SecurityBlockReason.apiHook,
    // 🔒 [allowlist] أب مش explorer.exe ولا نفس الـexe → حجب فوري (راجع
    // SecurityBlockReason.unexpectedParent). kill switch = مفتاح parent_process.
    SecurityBlockReason.unexpectedParent,
    // 🔒 [شاشة إضافية] حكم قطعي (عدّ مسارات عرض نشطة) ومؤكَّد بلقطتين، فبيحجب فورًا
    // من غير تأخير عشوائي. مش لاصق (مش في _stickyReasons): بيتفك أول ما الشاشة
    // الإضافية تتفصل. kill switch = مفتاح extra_display.
    SecurityBlockReason.extraDisplay,
    // 🔒 [Second screen only] نفس منطق extraDisplay (حكم قطعي ومؤكَّد بلقطتين، مش
    // لاصق). kill switch = مفتاح internal_display_off.
    SecurityBlockReason.internalDisplayOff,
  };

  /// 🔒 [المرحلة 2 - ٣] عدد مناطق RWX الخاصة في أول فحص native (خط الأساس).
  int? _execBaselineRwx;

  /// 🔒 [بند 2] نفس الفكرة لكل المناطق القابلة للتنفيذ (RX + RWX) — Frida الحديث
  /// بيحجز RW ويحوّلها RX فبيعدّي من حساب RWX. بنفس منطق [_execBaselineRwx] بالظبط
  /// (أول قياس = baseline، والنمو بيتحسب عنه)، وبيتشارك بين الفحص الدوري والـ timer
  /// السريع ([_fastExecTick]).
  int? _execBaselineExec;

  /// 🔒 [بند 4] أعلى نمو RWX اتلقط في الجلسة. مع [_execPeakGrowth] بيتستخدموا كإشارة
  /// "latched" في دمج الإشارات ([_combinedSignals]): نافذة RWX/exec مؤقتة اتقفلت قبل
  /// الفحص الدوري لسه بتتحسب (المهاجم مايقدرش يهرب منها بإنه يحرّر الذاكرة بعد الحقن).
  int _rwxPeakGrowth = 0;

  /// أعلى نمو exec اتلقط في الجلسة (لوج فقط): بيتسجّل كل ما يعلى، عشان تحدد
  /// [SecurityPolicy.execGrowthThreshold] من استخدام عادي حقيقي.
  int _execPeakGrowth = 0;
  String _lastRwxLogKey = '';
  String _lastExecLogKey = '';

  /// buckets اللي الـ timer السريع قيّمها في الجلسة دي: كل bucket بتتقيّم مرة واحدة
  /// منه (عشان نمو مستمر ما يعملش فحص فوري + سطر لوج كل ~0.7 ثانية). الفحص الدوري
  /// بيفضل بيقيّمها كل مرة زي الأول، فمفيش اكتشاف بيضيع.
  final Set<String> _fastSeenBuckets = <String>{};

  /// 🔒 [بند 2] الـ timer السريع لمسح exec الخفيف.
  Timer? _fastExecTimer;
  bool _fastExecBusy = false;

  /// اكتشاف لقطه الـ timer السريع (نافذة RWX/exec مؤقتة ممكن تكون اختفت قبل الفحص
  /// الدوري)، بيستنى هنا لحد ما [_scan] يستهلكه ويطبّق عليه نفس السياسة.
  _Detection? _fastDetection;
  String _lastHookInfo = '';

  /// 🔒 [تقوية فحص الـ hooks] تتبّع نبض المراقب المستمر (native). لو العدّاد فضل
  /// ثابت في [_hookStallLimit] فحوصات متتالية يبقى الـ thread اتوقّف.
  static const int _hookStallLimit = 2;
  int? _lastHookBeat;
  int _hookStallCount = 0;
  bool _hookWatchdogInactiveLogged = false;

  /// 🔒 [المرحلة ٤] تتبّع نبض thread المراقبة البنيوي (structural_checks.cpp): آخر
  /// قيمة، ووقت آخر مرة اتغيّرت فيها، وعدد الفحوصات (لمهلة السماح بعد الإقلاع).
  int? _lastStructBeat;
  DateTime? _lastStructBeatChange;
  int _structScanCount = 0;
  DateTime? _lastStructCheckAt;
  String _lastCategoryKey = '';

  /// آخر قيمة enforce اتبعتت لـ native (null = لسه ما اتبعتتش).
  bool? _hookEnforcedSent;

  /// 🔒 [تطوير ١] تسجيل مرة واحدة بس لو الإشعار الفوري مش شغّال (تشخيص، مش
  /// حجب)، عشان ما نكررش نفس السطر في اللوج كل فحص دوري.
  bool _dllNotifyInactiveLogged = false;

  /// 🔒 [تحسين الدقة - ٢] تتبّع تأكيد الـthread الغريب: مفتاح (عنوان:نوع) آخر
  /// لقطة، ووقت أول ظهور ليها، واتأكدت ولا لأ. أي فحص من غير الإشارة دي (أو
  /// بعنوان مختلف) بيصفّر التتبّع، فالتأكيد = "متتالي" فعلًا.
  String? _ftKey;
  DateTime? _ftFirstSeen;
  bool _ftConfirmed = false;

  /// 🔒 [تحسين الدقة - ٣] عدد مناطق RWX الخاصة في أول فحص native. منفصل عن
  /// [_execBaselineRwx] عمدًا (اللي بيتحدد بس لما فحص code_injection شغّال)،
  /// عشان الدمج مع الـthread يشتغل حتى لو code_injection مقفول من اللوحة، من غير
  /// ما نغيّر سلوك فحص code_injection نفسه.
  int? _firstScanRwx;

  /// 🔒 [بند 3 - RIP] آخر عيّنة RIP مؤكَّدة اتسجّلت في اللوج (عشان ما نكرّرش السطر).
  String _liveRipLoggedKey = '';

  /// 🔒 [بند 3] كام فحص ورا بعض كانت فيه الفحوصات نفسها معطّلة.
  int _checkFailStreak = 0;

  /// 🔒 مراقبة الإدخال المحقون متركّبة في الـ runner دلوقتي؟ (عشان نشيلها لو
  /// الفحص اتقفل من لوحة التحكم.)
  bool _inputMonitorOn = false;
  String? _lastRemoteSummary;

  /// عدّاد الفحوصات النظيفة (للوج فقط).
  int _cleanScans = 0;
  String? _lastNativeSummary;

  /// حجب متأخر مجدول (عشوائي) — راجع [_scheduleBlock].
  Timer? _pendingTimer;
  bool _pendingStrong = false;
  SecurityBlockReason? _pendingReason;

  /// تُستدعى مرة واحدة بعد runApp(). بتعمل الفحص الأول فورًا، وبعدين دوريًا
  /// (راجع [_scheduleNext] للتوقيت العشوائي).
  void start() {
    SecurityLog.write('monitor', 'start | ${SecurityPolicy.describe()}');
    // 🛡️ إعدادات الفحوصات من السيرفر: الجلب بيبدأ هنا (لو ما بدأش أصلًا من
    // main.dart)، والفحص الأول بيستنى نتيجته (بحد أقصى ثواني قليلة، وبعدها
    // الافتراضي كله مفعّل). أي تغيّر لاحق في الإعدادات بيفك الحجب اللاصق للفحص
    // اللي اتقفل ويعيد الفحص فورًا.
    SecurityConfig.instance.changes.addListener(_onConfigChanged);
    SecurityConfig.instance.start();
    // 🔒 [تطوير ١] main() سجّل LdrRegisterDllNotification بقايمة ماركرز فاضية
    // (TamperGuard لسه مش متاح وقتها). دلوقتي القايمة الكاملة متاحة — كمّلها
    // أول حاجة، قبل حتى انتظار إعدادات السيرفر، عشان نقفل فترة "القايمة
    // فاضية" بأسرع ما يمكن (أوفرلايز زي Steam/RTSS ممكن تتحمّل بدري جدًا).
    unawaited(NativeSecurity.updateDllMonitorMarkers(TamperGuard.trustedModuleMarkers));
    unawaited(() async {
      await SecurityConfig.instance.ready;
      SecurityLog.write('monitor', 'config ${SecurityConfig.instance.describe()}');
      await _reportIntegrity();
      await _reportHardening();
      _scheduleFastExecScan();
    }());
    // 🔒 native (watchdog) بيبلّغنا لحظة ما يلقط hook جديد → فحص + حجب فورًا.
    NativeSecurity.setHookLatchedListener(_onHookLatched);
    unawaited(_runChecks());
    _scheduleNext();
  }

  /// 🔒 [إبلاغ فوري] بيتنادى من native لحظة ما الـ latch يسجّل hook جديد على دالة
  /// حرجة. بنشغّل فحص دلوقتي بدل ما ننتظر الفحص الدوري (٤–٧ ثواني)؛ وبما إن
  /// apiHook في [_immediateReasons] فالحجب بيتطبّق في نفس الفحص من غير تأخير.
  /// لو فيه فحص شغّال حاليًا ممكن يكون عدّى على خطوة الـ hook قبل الـ latch، فنعيد
  /// الفحص بعد ما يخلص (الفحص الدوري التالي مش هنستناه).
  void _onHookLatched() {
    SecurityLog.write('hook_watchdog', 'native push: hook latched -> immediate scan');
    final running = _inflight;
    if (running != null) {
      unawaited(running.whenComplete(() => _runChecks()));
    } else {
      unawaited(_runChecks());
    }
  }

  /// 🛡️ لما إعدادات الفحوصات تتغيّر من اللوحة: فك أي حجب (لاصق أو مجدول) تابع
  /// لفحص بقى مقفول، وبعدين فحص فوري (الحجب غير اللاصق بيتشال لوحده لو الفحص
  /// بقى نظيف).
  void _onConfigChanged() {
    final cfg = SecurityConfig.instance;
    final sticky = _sticky;
    if (sticky != null) {
      final id = securityCheckIds[sticky];
      if (id != null && !cfg.enforce(id)) {
        SecurityLog.write('block',
            'sticky released: check=$id is no longer enforced by server config');
        _sticky = null;
        if (blocked.value == sticky) blocked.value = null;
      }
    }
    final pending = _pendingReason;
    if (pending != null) {
      final id = securityCheckIds[pending];
      if (id != null && !cfg.enforce(id)) {
        SecurityLog.write('block',
            'pending block cancelled: check=$id is no longer enforced');
        _pendingTimer?.cancel();
        _pendingTimer = null;
        _pendingStrong = false;
        _pendingReason = null;
      }
    }
    unawaited(_runChecks());
  }

  /// 🔒 [الجزء 2] Timer واحد يعيد جدولة نفسه بمدة عشوائية مختلفة كل مرة، بدل
  /// Timer.periodic بفترة ثابتة.
  void _scheduleNext() {
    _timer?.cancel();
    final jitter = Duration(milliseconds: _rng.nextInt(_maxJitterMs));
    _timer = Timer(_minInterval + jitter, () {
      unawaited(_runChecks());
      _scheduleNext();
    });
  }

  /// 🔒 [بند 2] Timer سريع منفصل عن دورة الفحص الكاملة التقيلة (موديولات + hooks +
  /// threads): بينادي بس مسح exec الخفيف (VirtualQuery loop) كل ~0.6-0.9 ثانية،
  /// عشان نافذة RWX/exec مؤقتة (أجزاء من الثانية) ما تعدّيش بين فحصين دوريين
  /// (٤–٧ ثواني). لو لقط نمو فوق العتبة بيحفظ الاكتشاف في [_fastDetection] (عشان
  /// ما يضيعش لو النافذة اتقفلت) ويشغّل فحص فوري يطبّق عليه نفس السياسة.
  void _scheduleFastExecScan() {
    _fastExecTimer?.cancel();
    final jitter = _rng.nextInt(max(1, SecurityPolicy.execFastScanJitterMs));
    _fastExecTimer = Timer(
        Duration(milliseconds: SecurityPolicy.execFastScanIntervalMs + jitter),
        () => unawaited(_fastExecTick()));
  }

  Future<void> _fastExecTick() async {
    try {
      // حجب لاصق قايم = مفيش داعي نكمّل مسح. الفحص مقفول من اللوحة = نفس الكلام.
      if (!_fastExecBusy &&
          _sticky == null &&
          SecurityConfig.instance.runs('code_injection')) {
        _fastExecBusy = true;
        final scan = await NativeSecurity.scanExecPrivate();
        if (scan != null) {
          final d = _checkExecGrowth(
              rwx: scan.rwxPrivate,
              exec: scan.execPrivate,
              rwxKb: scan.rwxPrivateKb,
              source: 'fast');
          if (d != null && _fastDetection == null) {
            _fastDetection = d;
            SecurityLog.write('xmem',
                'fast scan caught ${d.detail ?? '-'} -> immediate scan');
            unawaited(_runChecks());
          }
        }
      }
    } catch (_) {
      // أي فشل هنا مش بيوقّف التطبيق (fail-open)؛ الفحص الدوري لسه شغّال.
    } finally {
      _fastExecBusy = false;
      _scheduleFastExecScan();
    }
  }

  /// 🔒 [بند 2] نمو مناطق الذاكرة الخاصة القابلة للتنفيذ عن أول قياس. مصدر واحد
  /// للفحص الدوري ([_scan]) والـ timer السريع ([_fastExecTick]):
  ///  • RWX: نفس السلوك القديم بالظبط (عتبة [SecurityPolicy.rwxGrowthThreshold]،
  ///    حجب حسب code_injection).
  ///  • exec (RX+RWX): عتبة مستقلة [SecurityPolicy.execGrowthThreshold]. لحد ما
  ///    [SecurityPolicy.execGrowthEnforced] تتحوّل true بتتسجّل وتتبلّغ *تقرير
  ///    فقط* (مفيش حجب) — راجع سبب الحذر (MediaKit/libmpv) هناك.
  /// بيرجّع اكتشاف قابل للحجب، أو null.
  _Detection? _checkExecGrowth({
    required int rwx,
    required int exec,
    required int rwxKb,
    required String source,
  }) {
    if (!SecurityConfig.instance.runs('code_injection')) return null;

    final rwxBase = _execBaselineRwx ??= rwx;
    final execBase = _execBaselineExec ??= exec;
    final rwxGrowth = rwx - rwxBase;
    final execGrowth = exec - execBase;
    if (rwxGrowth > _rwxPeakGrowth) _rwxPeakGrowth = rwxGrowth;

    if (execGrowth > _execPeakGrowth) {
      _execPeakGrowth = execGrowth;
      SecurityLog.write('xmem',
          'exec growth PEAK=$execGrowth base=$execBase now=$exec rwx=$rwx($rwxKb KB) src=$source');
    }

    final rwxStep = SecurityPolicy.rwxGrowthThreshold;
    if (rwxGrowth > rwxStep) {
      final bucket = (rwxGrowth ~/ rwxStep) * rwxStep;
      final key = 'rwx:$bucket';
      if (key != _lastRwxLogKey) {
        _lastRwxLogKey = key;
        SecurityLog.write('xmem',
            'rwx growth=$rwxGrowth base=$rwxBase now=$rwx kb=$rwxKb exec=$exec src=$source');
      }
      if (source != 'fast' || _fastSeenBuckets.add(key)) {
        final d = _gate(_Detection(SecurityBlockReason.codeInjection,
            'code_injection', 'rwx_growth>=$bucket',
            strong: true, checkId: 'code_injection'));
        if (d != null) return d;
      }
    }

    final execStep = SecurityPolicy.execGrowthThreshold;
    if (execGrowth > execStep) {
      final bucket = (execGrowth ~/ execStep) * execStep;
      final detail = 'exec_growth>=$bucket';
      final key = 'exec:$bucket';
      if (key != _lastExecLogKey) {
        _lastExecLogKey = key;
        SecurityLog.write('xmem',
            'exec growth=$execGrowth base=$execBase now=$exec rwx=$rwx($rwxKb KB) src=$source '
            'enforced=${SecurityPolicy.execGrowthEnforced}');
      }
      if (source != 'fast' || _fastSeenBuckets.add(key)) {
        if (SecurityPolicy.execGrowthEnforced) {
          final d = _gate(_Detection(SecurityBlockReason.codeInjection,
              'code_injection', detail,
              strong: true, checkId: 'code_injection'));
          if (d != null) return d;
        } else {
          // تقرير فقط (enforced=false): بيتبعت مرة لكل bucket في الجلسة.
          SecurityReporter.report('exec_growth',
              detail: detail, enforced: false, checkId: 'code_injection');
        }
      }
    }
    return null;
  }

  /// بيتنادى من زر "إعادة المحاولة" في شاشة الحظر. بيجيب أحدث إعدادات
  /// للفحوصات الأول (لو اتقفل الفحص اللي حاجبك من اللوحة، الحجب بيتفك هنا).
  Future<void> retry() async {
    try {
      await SecurityConfig.instance.refresh();
    } catch (_) {}
    await _runChecks();
  }

  /// 🔒 [المرحلة 1 - بند 2] فحص فوري قبل عملية حساسة. بيرجّع `true` لو مسموح
  /// تكمّل، و`false` لو لا (وقتها شاشة الحظر بتظهر لوحدها عبر [blocked]، فمش
  /// لازم تعرض أي رسالة تانية — بس اوقف العملية).
  ///
  /// [operation] اسم قصير للتقرير (`login` / `video_url` / `open_pdf` /
  /// `start_exam`). أي استثناء جوّه الفحص نفسه بيعتبر "مسموح" (fail-open) عشان
  /// عطل في الفحص ما يوقفش الطالب؛ التعطيل المشبوه المتكرر بيتغطى في فحص
  /// الصحة الدوري (checkFailure).
  Future<bool> guard(String operation) async {
    try {
      await SecurityConfig.instance.ready;
      // لو فحص دوري شغال حاليًا، استنى يخلص (عشان ما نشغّلش اتنين مع بعض).
      final running = _inflight;
      if (running != null) {
        try {
          await running;
        } catch (_) {}
      }
      // 🔒 [المرحلة 2 - ٦] إعادة فحص سلامة الملفات قبل العمليات الحساسة.
      if (SecurityPolicy.integrityRecheckOps.contains(operation) &&
          SecurityConfig.instance.runs('integrity_recheck')) {
        if (!await _recheckIntegrity(operation)) {
          SecurityLog.write('guard', 'op=$operation -> DENY (integrity recheck)');
          return false;
        }
      }
      var ok = await _evaluate(sensitiveOperation: operation);
      // 🔒 thread غريب اتشاف لأول مرة في الفحص ده (لسه ما اتأكدش): بدل ما نسمح
      // أو نحجب على لقطة واحدة، نستنى فاصل التأكيد ونعيد الفحص مرة واحدة. بيحصل
      // نادرًا جدًا (بس لو فيه thread غريب أصلًا)، فمفيش تأخير على الطالب العادي.
      if (ok &&
          SecurityPolicy.weakImmediateOnSensitiveOp &&
          _ftKey != null &&
          !_ftConfirmed) {
        SecurityLog.write('guard',
            'op=$operation foreign thread unconfirmed -> re-checking after ${SecurityPolicy.foreignThreadConfirmMinGapMs}ms');
        await Future<void>.delayed(Duration(
            milliseconds: SecurityPolicy.foreignThreadConfirmMinGapMs + 250));
        ok = await _evaluate(sensitiveOperation: operation);
      }
      SecurityLog.write('guard', 'op=$operation -> ${ok ? 'ALLOW' : 'DENY'}');
      return ok;
    } catch (e) {
      SecurityLog.write('guard', 'op=$operation -> ALLOW (check threw: $e)');
      return true;
    }
  }

  Future<void> _runChecks() {
    // فحص دوري واحد في المرة. لو فيه واحد شغال، نرجع نفس الـ Future.
    final running = _inflight;
    if (running != null) return running;
    final f = _evaluate()
        .then((_) {})
        .catchError((Object _) {})
        .whenComplete(() => _inflight = null);
    _inflight = f;
    return f;
  }

  // ── التقييم ───────────────────────────────────────────────────────────────

  /// بيشغّل الفحوصات ويطبّق السياسة. بيرجّع `true` = مسموح تكمّل.
  /// [sensitiveOperation] != null → حجب فوري (من غير تأخير عشوائي) لأن
  /// المطلوب قرار الآن مش بعد دقيقة.
  Future<bool> _evaluate({String? sensitiveOperation}) async {
    final ok = await _evaluateCore(sensitiveOperation: sensitiveOperation);
    // 🔒 [المرحلة 2 - ٥] حجب لاصق: مفيش "مسموح" طول ما فيه حجب قوي لسه قايم.
    final sticky = _sticky;
    if (sticky != null) {
      if (blocked.value != sticky) blocked.value = sticky;
      return false;
    }
    return ok;
  }

  Future<bool> _evaluateCore({String? sensitiveOperation}) async {
    // 🛡️ مفيش فحص بيشتغل قبل ما إعدادات الفحوصات توصل (أو تنتهي مهلتها
    // وتتحوّل للافتراضي)، عشان فحص مقفول من اللوحة ما يحجبش طالب في أول ثواني.
    await SecurityConfig.instance.ready;
    final detection = await _scan(operation: sensitiveOperation);

    if (detection == null) {
      // فحص نظيف: بنسجّل أول مرة وبعدين كل 10 فحوصات (عشان اللوج ما يتضخمش).
      if (_cleanScans++ % 10 == 0 || sensitiveOperation != null) {
        SecurityLog.write('scan',
            'clean (#$_cleanScans)${sensitiveOperation != null ? ' op=$sensitiveOperation' : ''}');
      }
      // (الإشارات الضعيفة المسجّلة بتنتهي بالوقت بس — مش بتتصفّر بفحص نظيف.)
      // في عملية حساسة وفي حجب قوي مجدول لسه ما اتنفّذش: نطبّقه الآن (ومنعاً
      // لعملية تعدّي والشاشة لسه ما ظهرتش).
      if (_pendingStrong && sensitiveOperation != null) {
        final r = _pendingReason;
        _pendingTimer?.cancel();
        _pendingTimer = null;
        _pendingStrong = false;
        _pendingReason = null;
        if (r != null) _applyBlock(r);
        return false;
      }
      // إشارة ضعيفة مجدولة وزالت قبل ما تتنفّذ: نلغيها. القوية بتفضل.
      if (!_pendingStrong) {
        _pendingTimer?.cancel();
        _pendingTimer = null;
        _pendingReason = null;
      }
      // كل الفحوصات سليمة: لو كانت الحالة محظورة من محاولة سابقة، نرفعها — إلا لو
      // الحجب لاصق (راجع [_sticky]).
      if (_sticky == null) {
        if (blocked.value != null) {
          SecurityLog.write('block', 'cleared (all checks clean)');
        }
        blocked.value = null;
      }
      // 🔒 [المرحلة 2 - ٤] في عملية حساسة: لو إشارة ضعيفة اتكرّرت كفاية خلال
      // النافذة (حتى لو الأداة اتقفلت قبل الفحص ده) نمنع العملية.
      if (sensitiveOperation != null) {
        // (_recentWeakReason بيتخطّى الإشارات اللي فحصها مش بيحجب، فمفيش منع
        // بدون شاشة حجب.)
        final weak = _recentWeakReason();
        if (weak != null) {
          SecurityLog.write('scan',
              'weak signal ${weak.name} seen >=${SecurityPolicy.weakWindowHits}x in last ${SecurityPolicy.weakWindowMinutes}min -> deny op=$sensitiveOperation');
          _applyBlock(weak);
          return false;
        }
      }
      return !_pendingStrong;
    }

    final immediate = sensitiveOperation != null;
    _cleanScans = 0;
    SecurityLog.write(
        'scan',
        'DETECTED event=${detection.event} reason=${detection.reason.name} '
        'code=${securityErrorCodes[detection.reason]} strong=${detection.strong} '
        'check=${detection.checkId} detail=${detection.detail ?? '-'}'
        '${immediate ? ' op=$sensitiveOperation' : ''}');

    if (!detection.strong) {
      final n = _recordWeakHit(detection.reason);
      // أول ظهور: تسجيل بس (enforced=false) — عشان تشوف الـ false positives.
      SecurityReporter.report(detection.event,
          detail: detection.detail,
          enforced: false,
          checkId: detection.checkId);
      SecurityLog.write('scan',
          'weak signal ${detection.reason.name} hits=$n/${SecurityPolicy.weakWindowHits} in ${SecurityPolicy.weakWindowMinutes}min');
      if (immediate && SecurityPolicy.weakImmediateOnSensitiveOp) {
        // 🔒 عملية حساسة: أي إشارة ضعيفة اتلقطت دلوقتي = حجب فوري من غير عدّ.
        // (فحص مقفول/مراقبة فقط من اللوحة = تقرير بس ومسموح.)
        if (!SecurityConfig.instance.enforce(detection.checkId)) {
          SecurityLog.write('scan',
              'weak signal on op=$sensitiveOperation but NOT enforced (server config) -> allow');
          return true;
        }
        SecurityLog.write('scan',
            'weak signal ${detection.reason.name} on sensitive op=$sensitiveOperation -> immediate block (no counting)');
      } else {
        if (n < SecurityPolicy.weakWindowHits) return true;
        if (!SecurityConfig.instance.enforce(detection.checkId)) {
          SecurityLog.write('scan',
              'weak signal confirmed but NOT enforced (server config) -> allow');
          return true;
        }
      }
    }
    // (الإشارات القوية هنا جاية من _scan بعد ما اتأكدنا إن فحصها مفعّل
    // ومفيش وضع مراقبة شامل — راجع [_gate].)

    SecurityReporter.report(detection.event,
        detail: detection.detail, checkId: detection.checkId);
    // 🔒 [تسريع الـ thread] مسار «thread بدايته private ومؤكَّد» المنفرد (detail بيبدأ
    // بـ `private_start_thread`) بقى فوري هو كمان بدل التأخير العشوائي 3–15 ثانية.
    // المسار المدعوم بإشارة تانية detail بتاعه بيبدأ بـ `thread:` فمش داخل هنا، فباقي
    // الحالات الأضعف لسه بتتأخر. مفتاح الإيقاف: foreign_thread من اللوحة (أو
    // SecurityPolicy.privateStartThreadStandaloneBlock = false).
    final immediateNow = immediate ||
        (SecurityPolicy.immediateBlockNearZeroFp &&
            detection.strong &&
            (_immediateReasons.contains(detection.reason) ||
                (detection.detail?.startsWith('private_start_thread') ??
                    false)));
    if (immediateNow) {
      if (!immediate) {
        SecurityLog.write('scan',
            'near-zero-FP check ${detection.reason.name} -> immediate block (no random delay)');
      }
      // أي حجب مجدول قديم بيتلغي عشان ما يرجعش يكتب فوق السبب الأدق.
      _pendingTimer?.cancel();
      _pendingTimer = null;
      _pendingStrong = false;
      _pendingReason = null;
      _applyBlock(detection.reason);
    } else {
      _scheduleBlock(detection.reason, strong: detection.strong);
    }
    return false;
  }

  /// 🔒 [بند 3] حجب متأخر بمدة عشوائية، عشان المهاجم ما يقدرش يربط لحظة
  /// الحجب بالفحص اللي سببه.
  void _scheduleBlock(SecurityBlockReason reason, {required bool strong}) {
    if (blocked.value == reason) return;
    if (_pendingTimer != null) {
      // في حجب مجدول: إلا لو الجديد قوي والمجدول ضعيف، سيبه.
      if (_pendingStrong || !strong) return;
      _pendingTimer?.cancel();
    }
    final minSec =
        strong ? SecurityPolicy.strongDelayMinSec : SecurityPolicy.weakDelayMinSec;
    final maxSec =
        strong ? SecurityPolicy.strongDelayMaxSec : SecurityPolicy.weakDelayMaxSec;
    final delaySec = minSec + _rng.nextInt(max(1, maxSec - minSec + 1));
    _pendingStrong = strong;
    _pendingReason = reason;
    SecurityLog.write('block',
        'scheduled reason=${reason.name} code=${securityErrorCodes[reason]} strong=$strong in ${delaySec}s');
    _pendingTimer = Timer(Duration(seconds: delaySec), () {
      _pendingTimer = null;
      _pendingStrong = false;
      _pendingReason = null;
      _applyBlock(reason);
    });
  }

  void _applyBlock(SecurityBlockReason reason) {
    final checkId = securityCheckIds[reason];
    if (checkId != null && !SecurityConfig.instance.enforce(checkId)) {
      SecurityLog.write('block',
          'skipped (check=$checkId not enforced by server config) reason=${reason.name}');
      return;
    }
    SecurityLog.write('block',
        'APPLIED reason=${reason.name} code=${securityErrorCodes[reason]}');
    // تسجيل صامت فقط — مفيش أي نص بيفضح السبب في واجهة المستخدم.
    blocked.value = reason;
    // 🔒 [المرحلة 2 - ٥] الحجب القوي بيفضل لحد إعادة التشغيل.
    if (SecurityPolicy.stickyStrongBlock && _stickyReasons.contains(reason)) {
      _sticky = reason;
      SecurityLog.write('block', 'sticky until restart: ${reason.name}');
    }
  }

  // ── نافذة الإشارات الضعيفة ────────────────────────────────────────────────

  void _pruneWeak(List<DateTime> hits, DateTime now) {
    final cutoff =
        now.subtract(Duration(minutes: SecurityPolicy.weakWindowMinutes));
    hits.removeWhere((t) => t.isBefore(cutoff));
  }

  /// بيسجّل ظهور إشارة ضعيفة ويرجّع عدد مرات ظهورها في النافذة الحالية.
  int _recordWeakHit(SecurityBlockReason reason) {
    final hits = _weakHits.putIfAbsent(reason, () => <DateTime>[]);
    final now = DateTime.now();
    hits.add(now);
    _pruneWeak(hits, now);
    return hits.length;
  }

  /// أول إشارة ضعيفة وصلت حد التكرار في النافذة الحالية وفحصها بيحجب (حسب
  /// لوحة التحكم)، أو null.
  SecurityBlockReason? _recentWeakReason() {
    final now = DateTime.now();
    for (final e in _weakHits.entries) {
      _pruneWeak(e.value, now);
      final id = securityCheckIds[e.key];
      if (id != null && !SecurityConfig.instance.enforce(id)) continue;
      if (e.value.length >= SecurityPolicy.weakWindowHits) return e.key;
    }
    return null;
  }

  // ── إعادة فحص السلامة قبل العمليات الحساسة ────────────────────────────────

  /// 🔒 [المرحلة 2 - ٦] true = تكمّل. false = اتحجبت (integrityFailed، لاصق).
  /// null من الـ runner (قديم/timeout) = مفيش حكم → تكمّل (fail-open زي الباقي).
  Future<bool> _recheckIntegrity(String operation) async {
    final r = await NativeSecurity.recheckIntegrity();
    if (r == null) {
      SecurityLog.write('integrity', 'recheck unavailable op=$operation');
      return true;
    }
    if (!r.failed) return true;
    final detail = r.detail.isEmpty ? r.reason : '${r.reason}: ${r.detail}';
    final enforce = r.enforced && SecurityConfig.instance.enforce('integrity_recheck');
    SecurityLog.write('integrity',
        'recheck FAILED op=$operation $detail enforced=$enforce');
    SecurityReporter.report('integrity_recheck_failed',
        detail: detail, enforced: enforce, checkId: 'integrity_recheck');
    if (!enforce) return true;
    _applyBlock(SecurityBlockReason.integrityFailed);
    return false;
  }

  // ── الفحوصات ─────────────────────────────────────────────────────────────

  /// 🔒 [شاشات] تصنيف حالة الشاشات لمخالفة (أو none). بيحترم مفاتيح السيرفر:
  /// المخالفة بتتعدّ بس لو فحصها شغّال (للحجب أو للمراقبة).
  _DisplayViolation _classifyDisplays(DisplayConfigStatus s) {
    final cfg = SecurityConfig.instance;
    if (s.activeCount > 1) {
      return cfg.runs('extra_display')
          ? _DisplayViolation.extra
          : _DisplayViolation.none;
    }
    if (s.activeCount == 1 && s.internalOff) {
      return cfg.runs('internal_display_off')
          ? _DisplayViolation.internalOff
          : _DisplayViolation.none;
    }
    return _DisplayViolation.none;
  }

  void _resetDisplayState() {
    _displayFirstSeen = null;
    _displayKindSeen = null;
  }

  /// 🔒 [شاشات] بيرجّع اكتشاف قوي لو فيه مخالفة ومأكَّدة، وإلا null.
  ///
  ///  • شاشة واحدة عادية (لابتوب بشاشته الداخلية، أو مكتبي بشاشة HDMI واحدة)
  ///    = null دايمًا، مهما كان عدد كروت الشاشة.
  ///  • أكتر من شاشة نشطة → [SecurityBlockReason.extraDisplay] (0xE1FC).
  ///  • شاشة داخلية مُطفأة + الشغل على الكابل بس (Second screen only) →
  ///    [SecurityBlockReason.internalDisplayOff] (0xE201).
  ///  • الفحص الدوري: لازم لقطتين متتاليتين من نفس النوع بفاصل
  ///    [SecurityPolicy.extraDisplayConfirmMinGapMs] على الأقل (بيفلتر الحالات
  ///    العابرة: دوك، تغيير دقة، غطاء اللابتوب، نوم).
  ///  • عملية حساسة (فيديو / PDF / امتحان / دخول): إعادة فحص واحدة بعد
  ///    [SecurityPolicy.extraDisplayGuardRecheckMs] ثم قرار فوري.
  ///  • مفيش حكم (runner قديم / الاستعلام فشل / جلسة RDP) = null (fail-open).
  Future<_Detection?> _checkDisplays({String? operation}) async {
    final cfg = SecurityConfig.instance;
    if (!cfg.runs('extra_display') && !cfg.runs('internal_display_off')) {
      _resetDisplayState();
      return null;
    }
    final status = await NativeSecurity.displayStatus();
    if (status == null || !status.ok) {
      _resetDisplayState();
      _logDisplaySummary(status == null ? 'unavailable' : 'query-failed');
      return null;
    }
    _logDisplaySummary(status.toString());
    final kind = _classifyDisplays(status);
    if (kind == _DisplayViolation.none) {
      _resetDisplayState();
      return null;
    }

    DisplayConfigStatus confirmed = status;
    if (operation != null) {
      SecurityLog.write('display',
          '${kind.name} on op=$operation ($status) -> re-checking after ${SecurityPolicy.extraDisplayGuardRecheckMs}ms');
      await Future<void>.delayed(
          Duration(milliseconds: SecurityPolicy.extraDisplayGuardRecheckMs));
      final again = await NativeSecurity.displayStatus();
      if (again == null || !again.ok || _classifyDisplays(again) != kind) {
        _resetDisplayState();
        return null;
      }
      confirmed = again;
    } else {
      final now = DateTime.now();
      final firstSeen = _displayFirstSeen;
      if (firstSeen == null || _displayKindSeen != kind) {
        _displayFirstSeen = now;
        _displayKindSeen = kind;
        SecurityLog.write('display',
            '${kind.name} seen once ($status) - waiting for confirmation');
        return null;
      }
      if (now.difference(firstSeen).inMilliseconds <
          SecurityPolicy.extraDisplayConfirmMinGapMs) {
        return null;
      }
    }

    if (kind == _DisplayViolation.extra) {
      return _gate(_Detection(
          SecurityBlockReason.extraDisplay,
          'extra_display',
          'displays=${confirmed.activeCount} clone=${confirmed.cloned} types=${confirmed.types}',
          strong: true,
          checkId: 'extra_display'));
    }
    return _gate(_Detection(
        SecurityBlockReason.internalDisplayOff,
        'internal_display_off',
        'internal=off types=${confirmed.types}',
        strong: true,
        checkId: 'internal_display_off'));
  }

  /// بيكتب ملخّص حالة الشاشات في اللوج لما يتغيّر بس (عشان اللوج ما يتضخمش).
  void _logDisplaySummary(String summary) {
    if (summary == _lastDisplaySummary) return;
    _lastDisplaySummary = summary;
    SecurityLog.write('display', summary);
  }

  /// 🛡️ بيطبّق إعداد الفحص على اكتشاف: لو الفحص بيحجب (مفعّل ومفيش وضع مراقبة
  /// شامل) بيرجّع الاكتشاف عشان يتحجب. غير كده (مراقبة فقط) بيبلّغ لو تقارير
  /// الفحص شغّالة وبيرجّع null (والفحص التالي يكمّل عادي).
  _Detection? _gate(_Detection d) {
    if (SecurityConfig.instance.enforce(d.checkId)) return d;
    SecurityReporter.report(d.event,
        detail: d.detail, enforced: false, checkId: d.checkId);
    SecurityLog.write('scan',
        'monitor-only check=${d.checkId} event=${d.event} detail=${d.detail ?? '-'} (not enforced)');
    return null;
  }

  /// 🔒 [تقوية فحص الـ hooks] بيتابع نبض المراقب المستمر. بيرجّع وصف الإشارة
  /// (`watchdog_stalled(...)`) لو العدّاد ثابت في [_hookStallLimit] فحوصات
  /// متتالية، وإلا null. المراقب مش شغّال أصلًا (CreateThread فشل) = fail-open +
  /// سطر واحد في اللوج بس.
  String? _trackHookWatchdog(NativeCheckResult? native) {
    if (native == null) return null;
    if (!native.hookWatchdogActive) {
      if (!_hookWatchdogInactiveLogged) {
        _hookWatchdogInactiveLogged = true;
        SecurityLog.write('hook_watchdog', 'inactive (thread not started)');
      }
      _lastHookBeat = null;
      _hookStallCount = 0;
      return null;
    }
    final beat = native.hookWatchdogBeat;
    final last = _lastHookBeat;
    _lastHookBeat = beat;
    if (last == null || beat != last) {
      _hookStallCount = 0;
      return null;
    }
    _hookStallCount++;
    if (_hookStallCount >= _hookStallLimit) {
      return 'watchdog_stalled(beat=$beat,scans=$_hookStallCount)';
    }
    return null;
  }

  /// بيشغّل كل الفحوصات بالترتيب (قوية ثم ضعيفة) ويرجّع أول اكتشاف، أو null.
  /// كل فحص بيتنفّذ بس لو مفعّل أو تقاريره شغّالة (SecurityConfig.runs).
  Future<_Detection?> _scan({String? operation}) async {
    final cfg = SecurityConfig.instance;
    var debuggerCheckThrew = false;

    // 🔒 [المرحلة 2 - بند 7] فحوصات native من الـ runner (C++): debugger +
    // موديولات (Frida / DLL غريب) + VM. null = مش متاح (runner قديم/timeout)،
    // وساعتها بنرجع لفحوصات Dart القديمة زي ما كانت.
    final native = await NativeSecurity.runChecks(TamperGuard.trustedModuleMarkers);
    final nativeSummary =
        native == null ? 'native checks UNAVAILABLE (using Dart fallback)' : native.toString();
    if (nativeSummary != _lastNativeSummary) {
      _lastNativeSummary = nativeSummary;
      SecurityLog.write('native', nativeSummary);
    }

    // 🔒 [تقوية فحص الـ hooks] بلّغ native بوضع api_hook (حجب/مراقبة) عند أول
    // فحص وعند أي تغيير من لوحة التحكم، عشان بوابة السر ما تمنعش في المراقبة.
    if (native != null) {
      final hookEnforced = cfg.enforce('api_hook');
      if (_hookEnforcedSent != hookEnforced) {
        _hookEnforcedSent = hookEnforced;
        unawaited(NativeSecurity.setHookEnforced(hookEnforced));
      }
    }

    // 🔒 [تحسين الدقة] لازم يتنفّذ في كل فحص (حتى لو فحص تاني رجّع بدري) عشان
    // تصفير التتبّع يبقى دقيق، فبيتحسب هنا قبل أي return.
    if (native != null) _firstScanRwx ??= native.rwxPrivate;
    // 🔒 [بند 3] لو الفحص العادي (عنوان البداية المسجّل) ما لقطش حاجة، نرجع لعيّنة
    // RIP/EIP الحيّة (thread عنوان بدايته شرعي لكنه بينفّذ من ذاكرة private).
    if (native != null) _reportForeignThreadBlind(native);
    final ft = _trackForeignThread(native) ?? _liveRipAsForeignThread(native);

    // ── قوية ──
    if (cfg.runs('vm_dart')) {
      try {
        final vm = await VmFingerprint.detectedSignal();
        if (vm != null) {
          final d = _gate(_Detection(SecurityBlockReason.virtualMachine, 'vm', vm,
              strong: true, checkId: 'vm_dart'));
          if (d != null) return d;
        }
      } catch (_) {}
    }

    // 🔒 [المرحلة 2 - بند 9] إشارات VM native (CPUID + كروت الشاشة).
    if (native != null && native.vmSignal.isNotEmpty && cfg.runs('vm_native')) {
      final d = _gate(_Detection(
          SecurityBlockReason.virtualMachineNative, 'vm', native.vmSignal,
          strong: true, checkId: 'vm_native'));
      if (d != null) return d;
    }

    if (cfg.runs('debugger')) {
      // 🔒 [المرحلة ٣] `flags` لوحدها مؤيّد بس (راجع SecurityPolicy.
      // debuggerFlagsStandaloneBlock) — بتدخل في فئة env في _categorySignals.
      final flagsOnly = native != null && native.debuggerSignal == 'flags';
      if (native != null &&
          native.debugger &&
          (!flagsOnly || SecurityPolicy.debuggerFlagsStandaloneBlock)) {
        final d = _gate(_Detection(SecurityBlockReason.debugger, 'debugger',
            'native:${native.debuggerSignal}',
            strong: true, checkId: 'debugger'));
        if (d != null) return d;
      }
      try {
        if (TamperGuard.isDebuggerAttached()) {
          final d = _gate(const _Detection(
              SecurityBlockReason.debugger, 'debugger', 'dart',
              strong: true, checkId: 'debugger'));
          if (d != null) return d;
        }
      } catch (_) {
        debuggerCheckThrew = true;
      }
    }

    if (cfg.runs('frida')) {
      if (native != null && native.frida) {
        final d = _gate(_Detection(SecurityBlockReason.instrumentation,
            'instrumentation', 'module:${native.fridaModule}',
            strong: true, checkId: 'frida'));
        if (d != null) return d;
      }
      try {
        // (الفحص ده بيدوّر على موديولات frida + منفذ 27042؛ الموديولات متغطّية
        // native فوق، فبيفضل هنا أساسًا لفحص المنفذ.)
        if (await TamperGuard.isFridaDetected()) {
          final d = _gate(const _Detection(
              SecurityBlockReason.instrumentation, 'instrumentation', 'dart',
              strong: true, checkId: 'frida'));
          if (d != null) return d;
        }
      } catch (_) {}
    }

    // 🔒 [تطوير ٢ - تحديث] العملية الأب: ترقية من "مدعِّم بس" لحجب فوري مستقل.
    // الطالب بيفتح التطبيق من الـexe العادي (explorer.exe أو أي launcher
    // طبيعي)، ومفيش سبب شرعي يخلّي أب العملية يبقى واحد من ثنائيات فريدا نفسها
    // (القايمة في IsSuspiciousParentName ضيقة جدًا وحرفية، زي
    // _highConfidenceToolMarkers بالظبط). ⚠️ لازم تبقى `native.parentProcessSuspicious`
    // بالتحديد — `parentProcessUnknown` (الأب خلص/مقدرناش نوصله، حالة شائعة
    // وطبيعية جدًا) مالوش أي تأثير هنا خالص، ومتعمّد كده.
    if (native != null &&
        native.parentProcessSuspicious &&
        cfg.runs('parent_process')) {
      final d = _gate(_Detection(
          SecurityBlockReason.suspiciousParent,
          'parent_process',
          'process:${native.parentProcessName}',
          strong: true,
          checkId: 'parent_process'));
      if (d != null) return d;
    }

    // 🔒 [allowlist] الأب مش explorer.exe الأصلي ولا نفس الـexe (بدل الاعتماد على
    // أسماء معيّنة). الـexe / shortcut / pin to start / pin to taskbar / pin to
    // desktop كلها بتعدّي من explorer.exe. `parentProcessNotAllowed` بيبقى true
    // بس لو الأب معروف ومتأكدين إنه الأب الحقيقي (native بيرفض PID reuse
    // وبيرجّع unknown لو الأب خلص) — unknown = مفيش حكم (fail-open). نفس مفتاح
    // parent_process للتحكم من اللوحة؛ الحجب فوري ولاصق.
    if (native != null &&
        native.parentProcessNotAllowed &&
        SecurityPolicy.parentNotAllowedStandaloneBlock &&
        cfg.runs('parent_process')) {
      SecurityLog.write('parent',
          'not allowed: ${native.parentProcessName} @ ${native.parentProcessPath}');
      final d = _gate(_Detection(
          SecurityBlockReason.unexpectedParent,
          'parent_process',
          'not_allowed:${native.parentProcessName}',
          strong: true,
          checkId: 'parent_process'));
      if (d != null) return d;
    }

    // 🔒 [الجزء 2] بترجّع (اسم، مسار) أول DLL غير موثوق، أو null لو مفيش.
    // بنبلّغ بالاسم + المسار بعد إزالة اسم مستخدم ويندوز منه
    // ([SecurityReporter.sanitize])، عشان لو طلع false positive كتير يبان أنهي
    // DLL بالظبط وتضيفه لقايمة الاستثناءات في TamperGuard بدل ما تتخمّن.
    if (cfg.runs('untrusted_module')) {
      if (native != null) {
        if (native.untrustedName.isNotEmpty) {
          final d = _gate(_Detection(
              SecurityBlockReason.untrustedModule,
              'untrusted_module',
              '${native.untrustedName} @ ${native.untrustedPath}',
              strong: true,
              checkId: 'untrusted_module'));
          if (d != null) return d;
        }
      } else {
        try {
          final untrusted = TamperGuard.hasUntrustedModule();
          if (untrusted != null) {
            final d = _gate(_Detection(
                SecurityBlockReason.untrustedModule,
                'untrusted_module',
                '${untrusted.$1} @ ${untrusted.$2}',
                strong: true,
                checkId: 'untrusted_module'));
            if (d != null) return d;
          }
        } catch (_) {}
      }
    }

    // 🔒 [تطوير ١] نفس فكرة untrusted_module فوق، لكن من إشعار فوري
    // (LdrRegisterDllNotification، مسجّل من main() من أول لحظة في حياة
    // العملية) بدل لقطة دورية — بيمسك موديول اتحمّل وبعدين threads بتاعته
    // بقت جوّه نطاقه هو بالظبط (زي Frida المُعاد تسميته في `frida -f`: مش
    // manual-mapped فمش بيبان في foreign_thread، واسمه مش مطابق لقايمة
    // substrings فمش بيبان في frida/untrusted_module العاديين، لكن أي حاجة
    // برّه app_dir/win_dir هتتمسك هنا لحظة تحميلها مباشرة).
    // ⚠️ الفحص جوّه الكولباك مبسّط عمدًا (مسار/اسم بس، بلا IsModuleSigned —
    // راجع التعليق في native_checks.h)، يعني أضيق من untrusted_module العادي
    // (مفيش عفو "موقّع = موثوق" هنا). مفعّل افتراضيًا (dll_notify: (true, true)
    // في security_config.dart) بطلبك رغم كده — راجع تقارير event=dll_notify
    // بانتظام أول فترة (أوفرلايز موقّعة بتوقيع مش في الماركرز المعروفة، أو
    // اتحمّلت قبل ما updateDllMonitorMarkers يوصّل القايمة الكاملة، هي أرشح
    // مصدر false positive) وجاهز تقفله من لوحة التحكم فورًا لو لزم.
    if (native != null) {
      if (!native.dllNotifyActive) {
        if (!_dllNotifyInactiveLogged) {
          _dllNotifyInactiveLogged = true;
          SecurityLog.write(
              'dll_notify', 'inactive (API unavailable or registration failed)');
        }
      } else if (cfg.runs('dll_notify') &&
          native.dllNotifyUntrustedName.isNotEmpty) {
        final d = _gate(_Detection(
            SecurityBlockReason.untrustedModuleFast,
            'dll_notify',
            '${native.dllNotifyUntrustedName} @ ${native.dllNotifyUntrustedPath} '
                '(count=${native.dllNotifyUntrustedCount}/${native.dllNotifyTotalCount})',
            strong: true,
            checkId: 'dll_notify'));
        if (d != null) return d;
      }
    }

    // 🔒 [المرحلة 2 - ٢ + تقوية] hook على دوال الأمان. ثلاث مصادر بنفس الحجب
    // (نفس checkId = api_hook، فقفله من اللوحة بيقفلهم كلهم):
    //  1) hookSignal  : لقطة لحظية من الفحص الدوري (زي الأول).
    //  2) hookLatched : المراقب المستمر لقط hook (حتى لو اتشال بعدها بمللي ثواني).
    //  3) نبض المراقب واقف: thread المراقبة اتعمله suspend/kill (تعمية الفحص).
    // أي واحد منهم لوحده كفاية (إشارة قوية، من غير انتظار إشارات تانية).
    final watchdogStall = _trackHookWatchdog(native);
    if (native != null && cfg.runs('api_hook')) {
      String? hookDetail;
      var hookOwners = '';
      if (native.hookSignal.isNotEmpty) {
        hookDetail = native.hookSignal;
        hookOwners = native.hookSignalOwners.isNotEmpty
            ? native.hookSignalOwners
            : native.hookLatchedOwners;
      } else if (native.hookLatched.isNotEmpty) {
        hookDetail =
            'latched:${native.hookLatched}(hits=${native.hookLatchedHits})';
        hookOwners = native.hookLatchedOwners;
      } else if (watchdogStall != null) {
        hookDetail = watchdogStall;
      }
      if (hookDetail != null) {
        // 🔒 صاحب الـ hook في الأول (التفصيلة بتتقص عند ٢٠٠ حرف): AV/EDR (false
        // positive) = اسم DLL بتاعه، أداة حقن = غالبًا private-memory.
        if (hookOwners.isNotEmpty) hookDetail = 'by:$hookOwners | $hookDetail';
        final d = _gate(_Detection(
            SecurityBlockReason.apiHook, 'api_hook', hookDetail,
            strong: true, checkId: 'api_hook'));
        if (d != null) return d;
      }
    }

    // 🔒 [توسعة فحص الـ hooks] دوال عرضة لـ hooks شرعية (AV/EDR): عمرها ما
    // بتحجب. بنكتب في اللوج لما القيمة تتغيّر بس، وكمان بنبلّغ السيرفر
    // (enforced=false، تقرير فقط) عشان تشوف أنهي دوال بتتعمل لها hook على أجهزة
    // الطلبة فعلًا وبأي نسبة (AV/EDR = false positive محتمل) قبل ما تقرر تنقل
    // أي دالة منهم لـ kCritical في kTargets (native_checks.cpp). التقرير بيتبعت
    // مرة واحدة لكل قيمة مختلفة في الجلسة، وبيتحكم فيه مفتاح تقارير api_hook.
    if (native != null) {
      final infoKey = native.hookInfo.isEmpty
          ? ''
          : '${native.hookInfoOwners}|${native.hookInfo}';
      if (infoKey != _lastHookInfo) {
        _lastHookInfo = infoKey;
        // صاحب الـ hook (اسم الـ DLL + الشركة) في الأول: بيقولك أنهي مضاد فيروسات.
        final infoText = native.hookInfoOwners.isEmpty
            ? native.hookInfo
            : 'by:${native.hookInfoOwners} | ${native.hookInfo}';
        SecurityLog.write(
            'hook_info', native.hookInfo.isEmpty ? 'cleared' : infoText);
        if (native.hookInfo.isNotEmpty) {
          SecurityReporter.report('hook_info',
              detail: infoText, enforced: false, checkId: 'api_hook');
        }
      }
    }

    // 🔒 [المرحلة 2 - ٣ + بند 2] نمو مناطق الذاكرة الخاصة القابلة للتنفيذ عن أول
    // قياس (RWX بعتبته القديمة + exec بعتبة مستقلة، راجع [_checkExecGrowth]).
    // التفاصيل الدقيقة في اللوج بس؛ التقرير بيتبعت بحزمة (bucket) عشان ما نبعتش
    // بلاغ جديد مع كل تغيّر رقم. لو الـ timer السريع لقط اكتشاف قبل كده بنطبّقه
    // الأول (نافذة مؤقتة ممكن تكون اتقفلت خلاص).
    if (native != null && cfg.runs('code_injection')) {
      final fast = _fastDetection;
      if (fast != null) {
        _fastDetection = null;
        return fast;
      }
      final d = _checkExecGrowth(
          rwx: native.rwxPrivate,
          exec: native.execPrivate,
          rwxKb: native.rwxPrivateKb,
          source: 'scan');
      if (d != null) return d;
    }

    // 🔒 [تحسين الدقة - ٣] الدمج بين إشارات: thread من ذاكرة MEM_PRIVATE (مؤكَّد
    // في فحصين، بند ٢) + أي إشارة مستقلة تانية في نفس الفحص = حجب قوي. الإشارتين
    // مستقلتين تمامًا (واحدة من قايمة threads والتانية من الموديولات/الذاكرة)،
    // فاحتمال تصادمهم العرضي في نفس اللحظة ضعيف جدًا حتى لو كل واحدة لوحدها مش
    // قطعية. الـthread لوحده (من غير مدعِّم) بيفضل في المسار الحذر تحت.
    // 🔒 thread بدايته المسجّلة في MEM_PRIVATE ومؤكَّد في فحصين = حجب قوي لوحده
    // (راجع SecurityPolicy.privateStartThreadStandaloneBlock). عيّنة RIP الحيّة
    // مش داخلة هنا: بتفضل تحتاج إشارة مدعِّمة من الشرط اللي بعده.
    if (ft != null &&
        ft.confirmed &&
        ft.isPrivateStart &&
        SecurityPolicy.privateStartThreadStandaloneBlock) {
      SecurityLog.write('scan',
          'foreign thread (private start, confirmed) -> instrumentation_confirmed standalone (${ft.detail})');
      final d = _gate(_Detection(
          SecurityBlockReason.instrumentationConfirmed,
          'instrumentation_confirmed',
          'private_start_thread: ${ft.detail}',
          strong: true,
          checkId: 'foreign_thread'));
      if (d != null) return d;
    }

    if (ft != null && native != null && ft.confirmed && ft.isPrivate) {
      final corroborators = <String>[];
      if (native.frida) corroborators.add('frida_module:${native.fridaModule}');
      if (native.untrustedName.isNotEmpty) {
        corroborators.add('untrusted_module:${native.untrustedName}');
      }
      // 🔒 [تطوير ١] نفس دمج untrusted_module، لكن من مصدر الإشعار الفوري —
      // مفيد خصوصًا لو dll_notify نفسه لسه "مراقبة فقط" من اللوحة (مبيحجبش
      // لوحده) بس بيقدر يدعّم إشارة الـthread الغريب المؤكَّدة هنا.
      if (native.dllNotifyUntrustedName.isNotEmpty &&
          native.dllNotifyUntrustedName != native.untrustedName) {
        corroborators.add('dll_notify:${native.dllNotifyUntrustedName}');
      }
      // 🔒 [تطوير ٢ - تحديث] العملية الأب بقى ليها فحص مستقل فوق (قبل الدمج
      // ده بكتير) بيرجع ويحجب قبل ما نوصل هنا أصلًا لو parent_process مفعّل.
      // السطر ده فضل بس كشبكة أمان: لو حد قفل parent_process تحديدًا من
      // اللوحة (enabled=false) بس سايب foreign_thread شغّال، لسه الإشارة
      // تقدر تدعّم التأكيد هنا من غير ما تحجب لوحدها.
      if (native.parentProcessSuspicious) {
        corroborators.add('parent_process:${native.parentProcessName}');
      }
      final rwxGrowth = native.rwxPrivate - (_firstScanRwx ?? native.rwxPrivate);
      if (rwxGrowth >= SecurityPolicy.rwxCorroborationGrowth) {
        corroborators.add('rwx_growth:$rwxGrowth');
      }
      if (corroborators.isNotEmpty) {
        SecurityLog.write('scan',
            'foreign thread (private, confirmed) + ${corroborators.join(' + ')} -> instrumentation_confirmed');
        final d = _gate(_Detection(
            SecurityBlockReason.instrumentationConfirmed,
            'instrumentation_confirmed',
            '${ft.detail} + ${corroborators.join(' + ')}',
            strong: true,
            checkId: 'foreign_thread'));
        if (d != null) return d;
      }
    }

    // 🔒 [المرحلة ٢ و٤ - خطة الحماية] (١) نبض المراقب البنيوي (fail-closed)،
    // (٢) تقارير كل إشارة بنيوية لوحدها (عشان تقيس الـbaseline وهي مراقبة فقط)،
    // (٣) تجميع الإشارات على فئات مستقلة: فئتين أو أكتر = حجب قوي لاصق.
    if (native != null) {
      if (cfg.runs('structural_watchdog')) {
        final w = _structuralWatchdog(native);
        if (w != null) {
          final d = _gate(w);
          if (d != null) return d;
        }
      }
      _reportStructural(native);

      final cats = _categorySignals(native, ft, dry: false);
      if (cats.length >= SecurityPolicy.minIndependentCategories) {
        final detail = _describeCategories(cats);
        SecurityLog.write('scan',
            '${cats.length} independent categories -> instrumentation_confirmed ($detail)');
        final d = _gate(_Detection(
            SecurityBlockReason.instrumentationConfirmed,
            'instrumentation_confirmed',
            'categories: $detail',
            strong: true,
            checkId: 'foreign_thread'));
        if (d != null) return d;
      } else {
        // dry-run: لو كل الفحوصات البنيوية كانت مفعّلة للحجب، كان هيحصل إيه؟ (بيخلّيك
        // تشوف في فترة المراقبة أنهي سيناريو كان هيتحجب من غير ما تحجب فعلًا).
        final dry = _categorySignals(native, ft, dry: true);
        final key = _describeCategories(dry);
        if (dry.isNotEmpty && key != _lastCategoryKey) {
          _lastCategoryKey = key;
          final would = dry.length >= SecurityPolicy.minIndependentCategories;
          SecurityLog.write('scan',
              '${would ? 'WOULD BLOCK (report-only)' : 'single category (no block)'}: $key');
          SecurityReporter.report(
              would ? 'would_block' : 'single_category_signal',
              detail: key,
              enforced: false,
              checkId: 'foreign_thread');
        }
      }
    }

    // 🔒 [بند 4] مسار بديل لنفس الحجب القوي: الدمج فوق معلّق بالكامل على تأكيد الـ
    // foreign thread (MEM_PRIVATE في فحصين). لو فجوة في الإشارة دي بالذات (الأداة
    // مش بتولّد thread غريب ظاهر، أو الـ thread اتزيّف عنوانه) كانت هتمنع تجميع
    // إشارات قوية موجودة فعلًا في نفس اللحظة. هنا: تركيبتين مختلفتين أو أكتر من
    // [_combinedSignals] (أب فريدا + IAT hook + نمو ذاكرة) = نفس
    // instrumentation_confirmed (نفس الكود ونفس مفتاح foreign_thread، حجب قوي لاصق)
    // من غير ما نستنى الـ thread. وصلنا هنا يعني المسار الأول ما رجعش حجب.
    if (native != null && cfg.runs('foreign_thread')) {
      final signals = _combinedSignals(native);
      if (signals.length >= 2) {
        SecurityLog.write('scan',
            '${signals.length} independent signals without foreign-thread confirmation '
            '(${signals.join(' + ')}) -> instrumentation_confirmed');
        final d = _gate(_Detection(
            SecurityBlockReason.instrumentationConfirmed,
            'instrumentation_confirmed',
            'combined: ${signals.join(' + ')}',
            strong: true,
            checkId: 'foreign_thread'));
        if (d != null) return d;
      }
    }

    // 🔒 [بند 3] فحص صحة الفحوصات: عملية حقيقية ليها دايمًا موديولات محمّلة
    // (على الأقل الـ exe و ntdll). لو القايمة رجعت فاضية بشكل متكرر، يبقى حد
    // بيعطّل/يعمل hook على الفحص نفسه.
    if (cfg.runs('check_failure') &&
        _checkHealthTripped(debuggerCheckThrew,
            nativeModuleCount: native?.moduleCount)) {
      final d = _gate(_Detection(SecurityBlockReason.checkFailure,
          'check_failure', 'streak=$_checkFailStreak',
          strong: true, checkId: 'check_failure'));
      if (d != null) return d;
    }

    // 🔒 [الجزء 1] التأكد إن حماية منع التسجيل لسه شغالة (وإعادة تطبيقها لو
    // اتشالت). null = مفيش حكم → fail-open زي باقي الفحوصات.
    if (cfg.runs('capture_protection')) {
      try {
        final protected = Win32Bindings.verifyScreenCaptureProtection();
        if (protected == false) {
          _captureLostStreak++;
          if (_captureLostStreak >= 2) {
            final d = _gate(const _Detection(
                SecurityBlockReason.captureProtectionLost,
                'capture_protection_lost',
                null,
                strong: true,
                checkId: 'capture_protection'));
            if (d != null) return d;
          }
        } else {
          _captureLostStreak = 0;
        }
      } catch (_) {}
    }

    // 🔒 التحكم عن بُعد: (١) جلسة Remote Desktop = إشارة قوية (حجب على التطبيق
    // كله بكود خطأ، زي باقي الفحوصات). (٢) الإدخال المحقون بيتقيّم تحت كإشارة
    // ضعيفة. مفيش حكم لو الـ runner قديم (null → fail-open).
    final runSession = cfg.runs('remote_session');
    final runInput = cfg.runs('remote_input');
    RemoteControlStatus? remote;
    if (runSession || runInput || _inputMonitorOn) {
      remote = await NativeSecurity.remoteControl(
          monitorInput: runInput,
          windowMs: SecurityPolicy.injectedWindowMs);
      _inputMonitorOn = runInput && (remote?.inputMonitorActive ?? false);
      final summary = remote == null ? 'unavailable' : remote.toString();
      if (summary != _lastRemoteSummary) {
        _lastRemoteSummary = summary;
        SecurityLog.write('remote', summary);
      }
    }
    if (runSession && remote != null && remote.remoteSession) {
      final d = _gate(_Detection(SecurityBlockReason.remoteSession,
          'remote_session', remote.sessionProtocol,
          strong: true, checkId: 'remote_session'));
      if (d != null) return d;
    }

    // 🔒 [شاشات] (١) أكتر من شاشة نشطة (HDMI / بروجكتر / Duplicate) = حجب 0xE1FC.
    // (٢) Second screen only: الشاشة الداخلية مُطفأة والشغل على الكابل بس =
    // حجب 0xE201. شاشة واحدة عادية (لابتوب / مكتبي) عمرها ما بتتحجب.
    // fail-open لو الفحص مش متاح.
    final displayDetection = await _checkDisplays(operation: operation);
    if (displayDetection != null) return displayDetection;

    // 🔒 [المرحلة 2 - ٧] أداة عالية الثقة (debugger/اعتراض) شغّالة وإحنا في عملية
    // حساسة: حجب فوري بالاسم، من غير ما نستنى تأكيد الإشارة الضعيفة.
    if (operation != null &&
        SecurityPolicy.highConfidenceToolOps.contains(operation) &&
        cfg.runs('known_tool_hc')) {
      try {
        final hc = TamperGuard.detectHighConfidenceTool();
        if (hc != null) {
          final d = _gate(_Detection(SecurityBlockReason.knownToolHighConfidence,
              'known_tool_hc', hc,
              strong: true, checkId: 'known_tool_hc'));
          if (d != null) return d;
        }
      } catch (_) {}
    }

    // ── ضعيفة ──
    // (الحجب/المراقبة للإشارة الضعيفة بيتقرّر في _evaluateCore بعد عدّ التكرار.)
    // 🔒 [إضافة] thread بعنوان بداية برّه أي موديول معروف (manual-mapped code).
    // مستقل عن فحص الموديولات (instrumentation/untrustedModule) وعن توقيت فحص
    // RWX (code_injection) — بيغطي تحديدًا حالة `frida -f` (spawn) اللي الحقن فيها
    // بيحصل قبل أول فحص أصلًا.
    // 🔒 [تحسين الدقة] المصدر اتصنّف في الـ runner (الـ MEM_IMAGE الموثوق اتشال
    // هناك)، وهنا: أول ظهور = تقرير بس (مش بيتعدّ كإشارة ضعيفة)، ولما نفس
    // العنوان يتأكد في فحص تاني بيتحوّل لإشارة ضعيفة بتتعدّ في النافذة المنزلقة
    // زي قبل كده. (التصعيد لحجب قوي بيحصل بس بالدمج فوق، مش هنا.)
    if (ft != null) {
      if (ft.confirmed) {
        return _Detection(SecurityBlockReason.foreignThread, 'foreign_thread',
            ft.detail,
            strong: false, checkId: 'foreign_thread');
      }
      SecurityReporter.report('foreign_thread_unconfirmed',
          detail: ft.detail, enforced: false, checkId: 'foreign_thread');
      SecurityLog.write('scan',
          'foreign thread seen once (${ft.detail}) — waiting for confirmation in the next scan');
    }

    if (cfg.runs('known_tool')) {
      try {
        final tool = TamperGuard.detectKnownTool();
        if (tool != null) {
          return _Detection(SecurityBlockReason.knownTool, 'known_tool', tool,
              strong: false, checkId: 'known_tool');
        }
      } catch (_) {}
    }

    // 🔒 إدخال ماوس محقون متكرر (بصمة AnyDesk / TeamViewer ...). إشارة ضعيفة:
    // التقرير والحجب والعدّ بيتقرّروا في _evaluateCore. التفصيلة ثابتة (مش الرقم
    // الفعلي) عشان التقرير يتبعت مرة واحدة في الجلسة مش مع كل تغيّر في العدد.
    if (runInput &&
        remote != null &&
        remote.inputMonitorActive &&
        remote.injectedRecent >= SecurityPolicy.injectedClicksThreshold) {
      SecurityLog.write('remote',
          'injected input recent=${remote.injectedRecent} total=${remote.injectedTotal}');
      return _Detection(
          SecurityBlockReason.injectedInput,
          'remote_input',
          'injected_clicks>=${SecurityPolicy.injectedClicksThreshold}/${SecurityPolicy.injectedWindowMs ~/ 1000}s',
          strong: false,
          checkId: 'remote_input');
    }

    return null;
  }

  /// 🔒 [المرحلة ٢] الإشارات مصنّفة لفئات *مستقلة* (ذاكرة / threads / تعديل كود /
  /// بيئة). [dry]=true بيحسب بنفس المنطق لكن بيتجاهل «مفعّل للحجب» (للوج/تقرير
  /// «كان هيتحجب» أثناء فترة المراقبة). الإشارات بتدخل في الفئة بس لو فحصها مفعّل
  /// للحجب (أو dry)، فالفحص الجديد في وضع «مراقبة فقط» مش بيأثر على الحجب.
  Map<String, List<String>> _categorySignals(
      NativeCheckResult n, _ForeignThread? ft,
      {required bool dry}) {
    final cfg = SecurityConfig.instance;
    bool on(String id) => dry ? cfg.runs(id) : cfg.enforce(id);
    final out = <String, List<String>>{};
    void add(String cat, String sig) =>
        out.putIfAbsent(cat, () => <String>[]).add(sig);

    // ذاكرة
    if (on('structural_memory')) {
      if (n.mappedExecAllocs > 0) {
        add('memory', 'mapped_exec=${n.mappedExecAllocs}/${n.mappedExecKb}KB');
      }
      if (n.peNonImageExec > 0) {
        add('memory', 'pe_nonimage=${n.peNonImageExec}@${n.peNonImageFirst}');
      }
    }
    final rwxHit = _rwxPeakGrowth > SecurityPolicy.rwxGrowthThreshold;
    final execHit = SecurityPolicy.execGrowthEnforced &&
        _execPeakGrowth > SecurityPolicy.execGrowthThreshold;
    if ((dry ? cfg.runs('code_injection') : cfg.enforce('code_injection')) &&
        (rwxHit || execHit)) {
      add('memory', 'mem_growth:rwx=$_rwxPeakGrowth,exec=$_execPeakGrowth');
    }

    // threads
    if (ft != null &&
        ft.confirmed &&
        (ft.kind == 'private' || ft.kind == 'mapped')) {
      add('threads', ft.signal);
    }
    // 🔒 threads: latch الـ MEM_MAPPED التنفيذية (شبكة أمان، حقل native مستقل، مؤيّد
    // مش حاجب لوحده). في الحجب الفعلي بس لو SecurityPolicy.mappedLatchedThreadEnforced
    // = true (الافتراضي)؛ في dry-run بتظهر دايمًا (would_block).
    if (n.mappedLatchedThread.isNotEmpty &&
        (dry
            ? cfg.runs('foreign_thread')
            : (SecurityPolicy.mappedLatchedThreadEnforced &&
                cfg.enforce('foreign_thread'))) &&
        !(out['threads']?.contains(n.mappedLatchedThread) ?? false)) {
      add('threads', n.mappedLatchedThread);
    }

    // تعديل كود
    if (on('export_hooks') && n.exportHooks.isNotEmpty) {
      add('code_mod', 'export:${n.exportHooks}');
    }
    if (on('text_integrity') && n.textMismatch.isNotEmpty) {
      add('code_mod', 'text:${n.textMismatch}');
    }
    final iat = <String>[
      ...n.hookSignal.split(','),
      ...n.hookLatched.split(','),
    ].where((t) => t.startsWith('iat:')).toSet();
    if (iat.isNotEmpty) add('code_mod', 'iat:${iat.join('|')}');

    // بيئة (مؤيّدين: ما بيحجبوش لوحدهم)
    if (n.debugger &&
        n.debuggerSignal == 'flags' &&
        !SecurityPolicy.debuggerFlagsStandaloneBlock &&
        on('debugger')) {
      add('env', 'debugger:flags');
    }
    if (n.parentProcessNotAllowed && on('parent_process')) {
      add('env', 'parent:${n.parentProcessName}');
    }
    // 🔒 بصمة مجموعة DLLs (3 من lz32/cabinet/wininet/winhttp خلال ثانية): فئة env،
    // مؤيّد ضعيف جدًا (لازم فئة مستقلة تانية، مش بتحجب لوحدها أبدًا).
    if (SecurityPolicy.dllGroupCorroborates &&
        n.dllGroupHit.isNotEmpty &&
        on('dll_notify')) {
      add('env', 'dll_group=${n.dllGroupHit}');
    }
    // 🔒 حاملو handles بصلاحيات حقن (بنيوي، مش بالأسماء): فئة env (مؤيّد).
    if (on('handle_holders') && n.handleHolders > 0) {
      add('env',
          'handle_holders=${n.handleHolders}(${n.handleHoldersFirst})');
    }
    if (on('structural_names')) {
      if (n.fridaThreadNames > 0) {
        add('env', 'thread_names=${n.fridaThreadNames}');
      }
      if (n.fridaPipes > 0) add('env', 'pipes=${n.fridaPipes}');
    }
    return out;
  }

  String _describeCategories(Map<String, List<String>> cats) => cats.entries
      .map((e) => '${e.key}=[${e.value.join('|')}]')
      .join(' + ');

  /// 🔒 [المرحلة ٤] fail-closed على المراقب البنيوي نفسه: مش شغّال (CreateThread
  /// فشل) أو نبضه واقف أكتر من [SecurityPolicy.structuralStallSeconds] = تعطيل/
  /// تعديل مشبوه. بيتحجب حسب مفتاح structural_watchdog (مراقبة فقط افتراضيًا).
  _Detection? _structuralWatchdog(NativeCheckResult n) {
    _structScanCount++;
    final now = DateTime.now();
    // 🔒 فجوة طويلة بين فحصين (سكون/hibernate، أو الجهاز واقف) = النبض متأخر
    // بسبب الجهاز مش بسبب تعطيل: نصفّر عدّاد الوقوف بدل ما نحجب بعد الاستيقاظ.
    final prevCheck = _lastStructCheckAt;
    _lastStructCheckAt = now;
    if (prevCheck != null &&
        now.difference(prevCheck).inSeconds >=
            SecurityPolicy.structuralStallSeconds) {
      _lastStructBeatChange = now;
      return null;
    }
    String? detail;
    if (!n.structuralActive) {
      if (_structScanCount > SecurityPolicy.structuralInactiveGraceScans) {
        detail = 'inactive';
      }
    } else {
      if (_lastStructBeat != n.structuralBeat) {
        _lastStructBeat = n.structuralBeat;
        _lastStructBeatChange = now;
      } else {
        final since = now.difference(_lastStructBeatChange ?? now).inSeconds;
        if (since >= SecurityPolicy.structuralStallSeconds) {
          detail = 'stalled(beat=${n.structuralBeat},${since}s)';
        }
      }
    }
    if (detail == null) return null;
    return _Detection(SecurityBlockReason.checkFailure, 'check_failure',
        'structural_watchdog:$detail',
        strong: true, checkId: 'structural_watchdog');
  }

  /// 🔒 تقرير كل إشارة بنيوية لوحدها (enforced حسب إعداد الفحص). SecurityReporter
  /// بيمنع التكرار لنفس (حدث + تفصيلة)، فمفيش سبام.
  void _reportStructural(NativeCheckResult n) {
    final cfg = SecurityConfig.instance;
    void rep(String id, String event, String detail,
        {Map<String, String>? extra}) {
      if (!cfg.runs(id)) return;
      SecurityReporter.report(event,
          detail: detail,
          enforced: cfg.enforce(id),
          checkId: id,
          extra: extra);
    }

    // 🩺 تفاصيل تشخيصية (اسم الدالة / بايتات الذاكرة والقرص / وجهة القفزة) بتتبعت
    // مع بلاغي export_hooks_info و text_mismatch في custom_keys.
    final Map<String, String>? diagExtra = n.structuralDetail.isEmpty
        ? null
        : <String, String>{'structural_detail': n.structuralDetail};

    if (n.mappedExecAllocs > 0 || n.peNonImageExec > 0) {
      rep(
          'structural_memory',
          'structural_memory',
          'mapped_exec=${n.mappedExecAllocs}/${n.mappedExecKb}KB '
              'pe_nonimage=${n.peNonImageExec}@${n.peNonImageFirst} '
              'nonimg_exec=${n.nonImageExecAllocs}/${n.nonImageExecKb}KB');
    }
    if (n.exportHooks.isNotEmpty) {
      rep('export_hooks', 'export_hooks', n.exportHooks);
    }
    if (n.exportHooksInfo > 0) {
      rep('export_hooks', 'export_hooks_info', 'count=${n.exportHooksInfo}',
          extra: diagExtra);
    }
    if (n.textMismatch.isNotEmpty) {
      rep('text_integrity', 'text_mismatch', n.textMismatch, extra: diagExtra);
    }
    if (n.handleHolders > 0) {
      // 🔒 [منع السبام] مفتاح منع التكرار في SecurityReporter = (حدث + تفصيلة).
      // التفصيلة القديمة كانت فيها أرقام بتتغيّر كل فحص (h=عدد handles النظام،
      // ms=زمن الفحص، pid، صلاحيات...) فكل فحص كان بيبان "بلاغ جديد" والبلاغ
      // كان بيوصل كل دقيقة تقريبًا طول ما البرنامج (مثلاً Grammarly) شغّال.
      // دلوقتي التفصيلة ثابتة (العدد + اسم الملف بس)، والتفاصيل المتغيّرة
      // (pid/صلاحيات/أرقام الفحص) بتتبعت في custom_keys مرة واحدة مع أول بلاغ.
      final holderName = RegExp(r'^[^():]+')
              .firstMatch(n.handleHoldersFirst)
              ?.group(0)
              ?.trim() ??
          'unknown';
      rep('handle_holders', 'handle_holders',
          '${n.handleHolders} $holderName',
          extra: {
            'hh_first': n.handleHoldersFirst,
            'hh_info': n.handleHoldersInfo,
          });
    }
    // 🔒 الإشارتين الجداد: بيتبلّغوا دايمًا (لقياس الـ baseline على أجهزة الطلبة)،
    // و enforced بيعكس السياسة الفعلية مش مجرد مفتاح اللوحة.
    if (n.mappedLatchedThread.isNotEmpty && cfg.runs('foreign_thread')) {
      SecurityReporter.report('mapped_latched_thread',
          detail: n.mappedLatchedThread,
          enforced: SecurityPolicy.mappedLatchedThreadEnforced &&
              cfg.enforce('foreign_thread'),
          checkId: 'foreign_thread');
    }
    if (n.dllGroupHit.isNotEmpty && cfg.runs('dll_notify')) {
      SecurityReporter.report('dll_group',
          detail: n.dllGroupHit,
          enforced: SecurityPolicy.dllGroupCorroborates &&
              cfg.enforce('dll_notify'),
          checkId: 'dll_notify');
    }
    if (n.fridaThreadNames > 0 || n.fridaPipes > 0) {
      rep('structural_names', 'structural_names',
          'thread_names=${n.fridaThreadNames}(${n.fridaThreadNamesFirst}) pipes=${n.fridaPipes}');
    }
  }

  bool _blindLogged = false;

  /// 🔒 فحص الـ foreign thread «الأعمى»: لو native ما قدرش يفتح/يستعلم عن *أي*
  /// thread (`BLIND:` في ftDiag) أو وقف بدري (`early:`)، يبقى "مفيش إشارة" معناها
  /// "ما فحصناش" مش "سليم". بنبلّغ عنه (تقرير فقط، fail-open) عشان ما يعدّيش بصمت.
  void _reportForeignThreadBlind(NativeCheckResult n) {
    if (!SecurityConfig.instance.runs('foreign_thread')) return;
    final d = n.foreignThreadDiag;
    final blind = d.startsWith('BLIND:') || d.startsWith('early:');
    if (!blind) {
      _blindLogged = false;
      return;
    }
    SecurityReporter.report('foreign_thread_blind',
        detail: d, enforced: false, checkId: 'foreign_thread');
    if (!_blindLogged) {
      _blindLogged = true;
      SecurityLog.write('scan',
          'foreign-thread scan is BLIND — no thread could be checked ($d)');
    }
  }

  /// 🔒 [تحسين الدقة - ٢] بيحدّث تتبّع الـthread الغريب ويرجّع لقطته، أو null لو
  /// مفيش (أو الفحص مقفول تمامًا). التأكيد = نفس (العنوان + النوع) في فحصين
  /// متتاليين بينهم [SecurityPolicy.foreignThreadConfirmMinGapMs] على الأقل؛ أي
  /// فحص من غير الإشارة (أو بعنوان مختلف) بيصفّر العدّ من الأول.
  _ForeignThread? _trackForeignThread(NativeCheckResult? native) {
    if (native == null ||
        native.foreignThreadSignal.isEmpty ||
        !SecurityConfig.instance.runs('foreign_thread')) {
      _ftKey = null;
      _ftFirstSeen = null;
      _ftConfirmed = false;
      return null;
    }
    final key = '${native.foreignThreadAddress}:${native.foreignThreadKind}';
    final now = DateTime.now();
    if (_ftKey != key) {
      _ftKey = key;
      _ftFirstSeen = now;
      _ftConfirmed = false;
    } else if (!_ftConfirmed &&
        now.difference(_ftFirstSeen!).inMilliseconds >=
            SecurityPolicy.foreignThreadConfirmMinGapMs) {
      _ftConfirmed = true;
      SecurityLog.write('scan',
          'foreign thread CONFIRMED (same address in consecutive scans): ${native.foreignThreadSignal}');
    }
    // 🔒 [تقوية الـ threads] native أكّده بنفسه (فحصين من thread المراقبة أو الكود لسه
    // موجود بعد ما الـ thread خلص): مش محتاجين نستنى فحصين Dart كمان، وده بيغطّي
    // الـ threads القصيرة اللي كانت بتعدّي بين الفحوصات.
    if (!_ftConfirmed && native.foreignThreadLatched) {
      _ftConfirmed = true;
      SecurityLog.write('scan',
          'foreign thread CONFIRMED in native (latched): ${native.foreignThreadSignal}');
    }
    return _ForeignThread(
      signal: native.foreignThreadSignal,
      kind: native.foreignThreadKind,
      path: native.foreignThreadPath,
      confirmed: _ftConfirmed,
    );
  }

  /// 🔒 [بند 4] الإشارات القوية المستقلة اللي ممكن تتجمّع مع بعض في
  /// `instrumentation_confirmed` من غير ما تستنى تأكيد الـ foreign thread:
  ///  • parent_process: الأب من ثنائيات فريدا (native.parentProcessSuspicious).
  ///  • iat_hook: خانة IAT متغيّرة (بند 1: "iat:<func>" في hookSignal أو الـ latch).
  ///  • mem_growth: نمو RWX فوق [SecurityPolicy.rwxGrowthThreshold]، أو نمو exec فوق
  ///    [SecurityPolicy.execGrowthThreshold] — **بس لو** [SecurityPolicy.execGrowthEnforced]
  ///    = true (عتبة exec لسه ما اتعايرتش من بيانات حقيقية، فمينفعش نبني عليها حجب).
  /// كل فئة بتتعدّ مرة واحدة مهما كان عدد إشاراتها.
  List<String> _combinedSignals(NativeCheckResult native) {
    final out = <String>[];
    if (native.parentProcessSuspicious) {
      out.add('parent_process:${native.parentProcessName}');
    }
    final iat = <String>[
      ...native.hookSignal.split(','),
      ...native.hookLatched.split(','),
    ].where((t) => t.startsWith('iat:')).toSet();
    if (iat.isNotEmpty) out.add('iat_hook:${iat.join('|')}');
    final rwxHit = _rwxPeakGrowth > SecurityPolicy.rwxGrowthThreshold;
    final execHit = SecurityPolicy.execGrowthEnforced &&
        _execPeakGrowth > SecurityPolicy.execGrowthThreshold;
    if (rwxHit || execHit) {
      out.add('mem_growth:rwx=$_rwxPeakGrowth,exec=$_execPeakGrowth');
    }
    return out;
  }

  /// 🔒 [بند 3] بيحوّل عيّنة RIP/EIP الحيّة (native) لـ [_ForeignThread] مؤكَّد عشان
  /// تدخل في نفس مسار الحجب/الدمج بتاع الـthread الغريب. التأكيد (عيّنتين متتاليتين
  /// على نفس منطقة الذاكرة) بيحصل في native، فهنا confirmed = true دايمًا.
  /// لو [SecurityPolicy.liveRipEnforced] = false (الافتراضي الحالي true) بيتسجّل ويتبلّغ تقرير
  /// فقط ويرجّع null (مفيش حجب). نفس مفتاح foreign_thread في لوحة التحكم.
  _ForeignThread? _liveRipAsForeignThread(NativeCheckResult? native) {
    if (native == null || !SecurityConfig.instance.runs('foreign_thread')) {
      return null;
    }
    final confirmed = native.liveRipSignal;
    final pending = native.liveRipPending;
    if (confirmed.isEmpty) {
      if (pending.isNotEmpty) {
        SecurityReporter.report('live_rip_unconfirmed',
            detail: pending, enforced: false, checkId: 'foreign_thread');
      }
      return null;
    }
    final enforced = SecurityPolicy.liveRipEnforced;
    SecurityReporter.report('live_rip',
        detail: confirmed,
        enforced: enforced && SecurityConfig.instance.enforce('foreign_thread'),
        checkId: 'foreign_thread');
    if (!enforced) {
      if (_liveRipLoggedKey != confirmed) {
        _liveRipLoggedKey = confirmed;
        SecurityLog.write('scan',
            'live RIP in private memory CONFIRMED ($confirmed) — report only (liveRipEnforced=false)');
      }
      return null;
    }
    return _ForeignThread(
        signal: confirmed,
        kind: 'private',
        path: '',
        confirmed: true,
        fromLiveRip: true);
  }

  /// true لو التعطيل المشبوه اتأكد (وصلنا لعتبة الفشل المتتالي). الحجب/المراقبة/
  /// التقرير بيتقرّروا بعدها حسب إعداد check_failure (راجع [_gate]).
  bool _checkHealthTripped(bool debuggerCheckThrew, {int? nativeModuleCount}) {
    var broken = debuggerCheckThrew;
    if (nativeModuleCount != null) {
      // native (PEB walk) مش بيعتمد على handle للعملية، فهو المرجع لو متاح.
      if (nativeModuleCount <= 0) broken = true;
    } else {
      try {
        if (Win32Bindings.listOwnProcessModuleNames().isEmpty) broken = true;
      } catch (_) {
        broken = true;
      }
    }

    if (!broken) {
      _checkFailStreak = 0;
      return false;
    }

    _checkFailStreak++;
    SecurityLog.write('health',
        'checks broken streak=$_checkFailStreak/${SecurityPolicy.checkFailureThreshold} '
        '(debuggerCheckThrew=$debuggerCheckThrew nativeModules=$nativeModuleCount)');
    return _checkFailStreak >= SecurityPolicy.checkFailureThreshold;
  }

  /// 🔒 [المرحلة 2 - بند 8] لو أي إعداد تحصين فشل في الـ runner (`fail:<كود>`)،
  /// بنبلّغ بيه مرة. النجاح مش بيتبلّغ (عشان ما نزحمش السيرفر).
  Future<void> _reportHardening() async {
    try {
      final status = await NativeSecurity.hardeningStatus();
      SecurityLog.write('hardening', 'status=${status ?? 'unavailable'}');
      if (status != null && status.contains('fail')) {
        SecurityReporter.report('hardening_failed',
            detail: status, enforced: false);
      }
    } catch (_) {}
  }

  // ── سلامة الملفات (native) ───────────────────────────────────────────────

  /// 🔒 [بند 1] نتيجة فحص السلامة اللي الـ runner (C++) عملها قبل تشغيل الـ
  /// engine. هنا بنبلّغ بيها بس (لو كان وضع الـ enforce شغّال والفحص فشل
  /// فالتطبيق أصلاً ماكانش وصل لهنا).
  Future<void> _reportIntegrity() async {
    try {
      final raw = await _nativeChannel
          .invokeMethod<Map<Object?, Object?>>('getIntegrityStatus')
          .timeout(const Duration(seconds: 5));
      if (raw == null) {
        SecurityLog.write('integrity', 'status unavailable (null)');
        return;
      }
      final status = raw['status']?.toString();
      SecurityLog.write('integrity',
          'status=$status reason=${raw['reason'] ?? '-'} detail=${raw['detail'] ?? '-'} enforced=${raw['enforced']}');
      if (status != 'failed') return; // ok / not_configured: مفيش حاجة تتبلّغ
      final reason = raw['reason']?.toString() ?? '';
      final detail = raw['detail']?.toString() ?? '';
      SecurityReporter.report('integrity_failed',
          detail: detail.isEmpty ? reason : '$reason: $detail',
          enforced: raw['enforced'] == true);
    } catch (e) {
      // runner قديم من غير الـ method (MissingPluginException) أو أي فشل: تجاهل.
      SecurityLog.write('integrity', 'status query failed: $e');
    }
  }
}
