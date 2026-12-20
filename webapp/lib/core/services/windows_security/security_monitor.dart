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
import 'security_error_codes.dart';
import 'security_log.dart';
import 'security_policy.dart';
import 'security_reporter.dart';
import 'tamper_guard.dart';
import 'vm_fingerprint.dart';
import 'win32_bindings.dart';

/// نتيجة اكتشاف واحد: السبب اللي بيظهر ككود، واسم الحدث/التفصيلة للتقارير.
class _Detection {
  const _Detection(this.reason, this.event, this.detail, {required this.strong});
  final SecurityBlockReason reason;
  final String event;
  final String? detail;
  final bool strong;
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

  /// 🔒 [بند 3] كام فحص ورا بعض اتلقت فيه نفس الإشارة الضعيفة.
  final Map<SecurityBlockReason, int> _weakStreak =
      <SecurityBlockReason, int>{};

  /// 🔒 [بند 3] كام فحص ورا بعض كانت فيه الفحوصات نفسها معطّلة.
  int _checkFailStreak = 0;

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
    unawaited(_reportIntegrity());
    unawaited(_reportHardening());
    unawaited(_runChecks());
    _scheduleNext();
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

  /// بيتنادى من زر "إعادة المحاولة" في شاشة الحظر.
  Future<void> retry() => _runChecks();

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
      // لو فحص دوري شغال حاليًا، استنى يخلص (عشان ما نشغّلش اتنين مع بعض).
      final running = _inflight;
      if (running != null) {
        try {
          await running;
        } catch (_) {}
      }
      final ok = await _evaluate(sensitiveOperation: operation);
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
    final detection = await _scan();

    if (detection == null) {
      // فحص نظيف: بنسجّل أول مرة وبعدين كل 10 فحوصات (عشان اللوج ما يتضخمش).
      if (_cleanScans++ % 10 == 0 || sensitiveOperation != null) {
        SecurityLog.write('scan',
            'clean (#$_cleanScans)${sensitiveOperation != null ? ' op=$sensitiveOperation' : ''}');
      }
      _weakStreak.clear();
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
      // كل الفحوصات سليمة: لو كانت الحالة محظورة من محاولة سابقة، نرفعها.
      if (blocked.value != null) {
        SecurityLog.write('block', 'cleared (all checks clean)');
      }
      blocked.value = null;
      return !_pendingStrong;
    }

    final immediate = sensitiveOperation != null;
    _cleanScans = 0;
    SecurityLog.write(
        'scan',
        'DETECTED event=${detection.event} reason=${detection.reason.name} '
        'code=${securityErrorCodes[detection.reason]} strong=${detection.strong} '
        'detail=${detection.detail ?? '-'}'
        '${immediate ? ' op=$sensitiveOperation' : ''}');

    if (!detection.strong) {
      final n = (_weakStreak[detection.reason] ?? 0) + 1;
      _weakStreak[detection.reason] = n;
      // أول ظهور: تسجيل بس (enforced=false) — عشان تشوف الـ false positives.
      SecurityReporter.report(detection.event,
          detail: detection.detail, enforced: false);
      SecurityLog.write('scan',
          'weak signal ${detection.reason.name} streak=$n/${SecurityPolicy.weakConfirmScans}');
      if (n < SecurityPolicy.weakConfirmScans) return true;
      if (!SecurityPolicy.weakSignalsEnforced || SecurityPolicy.reportOnly) {
        SecurityLog.write('scan', 'weak signal confirmed but NOT enforced (policy) -> allow');
        return true;
      }
    } else if (SecurityPolicy.reportOnly) {
      SecurityLog.write('scan', 'strong signal but reportOnly=true -> allow');
      SecurityReporter.report(detection.event,
          detail: detection.detail, enforced: false);
      return true;
    }

    SecurityReporter.report(detection.event, detail: detection.detail);
    if (immediate) {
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
    if (SecurityPolicy.reportOnly) {
      SecurityLog.write('block', 'skipped (reportOnly) reason=${reason.name}');
      return;
    }
    SecurityLog.write('block',
        'APPLIED reason=${reason.name} code=${securityErrorCodes[reason]}');
    // تسجيل صامت فقط — مفيش أي نص بيفضح السبب في واجهة المستخدم.
    blocked.value = reason;
  }

  // ── الفحوصات ─────────────────────────────────────────────────────────────

  /// بيشغّل كل الفحوصات بالترتيب (قوية ثم ضعيفة) ويرجّع أول اكتشاف، أو null.
  Future<_Detection?> _scan() async {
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

    // ── قوية ──
    try {
      final vm = await VmFingerprint.detectedSignal();
      if (vm != null) {
        return _Detection(SecurityBlockReason.virtualMachine, 'vm', vm,
            strong: true);
      }
    } catch (_) {}

    // 🔒 [المرحلة 2 - بند 9] إشارات VM native (CPUID + كروت الشاشة).
    if (native != null && native.vmSignal.isNotEmpty) {
      if (SecurityPolicy.nativeVmEnforced) {
        return _Detection(
            SecurityBlockReason.virtualMachine, 'vm', native.vmSignal,
            strong: true);
      }
      SecurityReporter.report('vm', detail: native.vmSignal, enforced: false);
    }

    if (native != null && native.debugger) {
      return _Detection(SecurityBlockReason.debugger, 'debugger',
          'native:${native.debuggerSignal}',
          strong: true);
    }
    try {
      if (TamperGuard.isDebuggerAttached()) {
        return const _Detection(
            SecurityBlockReason.debugger, 'debugger', 'dart', strong: true);
      }
    } catch (_) {
      debuggerCheckThrew = true;
    }

    if (native != null && native.frida) {
      return _Detection(SecurityBlockReason.instrumentation,
          'instrumentation', 'module:${native.fridaModule}',
          strong: true);
    }
    try {
      // (الفحص ده بيدوّر على موديولات frida + منفذ 27042؛ الموديولات متغطّية
      // native فوق، فبيفضل هنا أساسًا لفحص المنفذ.)
      if (await TamperGuard.isFridaDetected()) {
        return const _Detection(
            SecurityBlockReason.instrumentation, 'instrumentation', 'dart',
            strong: true);
      }
    } catch (_) {}

    // 🔒 [الجزء 2] بترجّع (اسم، مسار) أول DLL غير موثوق، أو null لو مفيش.
    // بنبلّغ بالاسم + المسار بعد إزالة اسم مستخدم ويندوز منه
    // ([SecurityReporter.sanitize])، عشان لو طلع false positive كتير يبان أنهي
    // DLL بالظبط وتضيفه لقايمة الاستثناءات في TamperGuard بدل ما تتخمّن.
    if (native != null) {
      if (native.untrustedName.isNotEmpty) {
        return _Detection(SecurityBlockReason.untrustedModule,
            'untrusted_module', '${native.untrustedName} @ ${native.untrustedPath}',
            strong: true);
      }
    } else {
      try {
        final untrusted = TamperGuard.hasUntrustedModule();
        if (untrusted != null) {
          return _Detection(SecurityBlockReason.untrustedModule,
              'untrusted_module', '${untrusted.$1} @ ${untrusted.$2}',
              strong: true);
        }
      } catch (_) {}
    }

    // 🔒 [بند 3] فحص صحة الفحوصات: عملية حقيقية ليها دايمًا موديولات محمّلة
    // (على الأقل الـ exe و ntdll). لو القايمة رجعت فاضية بشكل متكرر، يبقى حد
    // بيعطّل/يعمل hook على الفحص نفسه.
    if (_checkHealthTripped(debuggerCheckThrew,
        nativeModuleCount: native?.moduleCount)) {
      return const _Detection(
          SecurityBlockReason.checkFailure, 'check_failure', null,
          strong: true);
    }

    // 🔒 [الجزء 1] التأكد إن حماية منع التسجيل لسه شغالة (وإعادة تطبيقها لو
    // اتشالت). null = مفيش حكم → fail-open زي باقي الفحوصات.
    try {
      final protected = Win32Bindings.verifyScreenCaptureProtection();
      if (protected == false) {
        _captureLostStreak++;
        if (_captureLostStreak >= 2) {
          return const _Detection(
              SecurityBlockReason.captureProtectionLost,
              'capture_protection_lost',
              null,
              strong: true);
        }
      } else {
        _captureLostStreak = 0;
      }
    } catch (_) {}

    // ── ضعيفة ──
    try {
      final tool = TamperGuard.detectKnownTool();
      if (tool != null) {
        return _Detection(SecurityBlockReason.knownTool, 'known_tool', tool,
            strong: false);
      }
    } catch (_) {}

    return null;
  }

  /// true لو التعطيل المشبوه اتأكد وكان مفعّل في السياسة. وفي كل الأحوال بيبلّغ
  /// مرة لما العتبة تتعدّى (حتى في وضع التقارير فقط).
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
    if (_checkFailStreak < SecurityPolicy.checkFailureThreshold) return false;

    SecurityReporter.report('check_failure',
        detail: 'streak=$_checkFailStreak',
        enforced: SecurityPolicy.checkFailureEnforced);
    return SecurityPolicy.checkFailureEnforced;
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
