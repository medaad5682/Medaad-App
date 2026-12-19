// 🪟 المنسّق المركزي لفحوصات VM/debugger/Frida: فحص فوري عند البدء + فحص
// دوري كل 5 ثواني طول عمر التطبيق. عند أي اكتشاف: تسجيل صامت (CrashReporter)
// + رفع حالة الحظر، اللي شاشة SecurityBlockOverlay بتستمع لها وتظهر نفس شكل
// "خطأ في الاتصال" المستخدم في باقي التطبيق.
library;

import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../crash_reporter.dart';
import 'security_error_codes.dart';
import 'tamper_guard.dart';
import 'vm_fingerprint.dart';
import 'win32_bindings.dart';

class SecurityMonitor {
  SecurityMonitor._();
  static final SecurityMonitor instance = SecurityMonitor._();

  // 🔒 [الجزء 2] بدل فترة ثابتة 5 ثواني (نمط سهل التوقّع/التفادي)، الفحص
  // الدوري بقى كل مدة عشوائية بين 4 و7 ثواني.
  static const _minInterval = Duration(seconds: 4);
  static const _maxJitterMs = 3000;
  static final Random _rng = Random();

  final ValueNotifier<SecurityBlockReason?> blocked =
      ValueNotifier<SecurityBlockReason?>(null);

  Timer? _timer;
  bool _checking = false;

  /// 🔒 [الجزء 1] عدد مرات الفحص المتتالية اللي طلعت فيها حماية منع التسجيل
  /// مفقودة. بنستنى مرتين ورا بعض قبل الحظر عشان لحظة عابرة (مثلاً النافذة
  /// بتتعمل من جديد) متحظرش طالب بريء.
  int _captureLostStreak = 0;

  /// تُستدعى مرة واحدة بعد runApp(). بتعمل الفحص الأول فورًا، وبعدين دوريًا
  /// (راجع [_scheduleNext] للتوقيت العشوائي).
  void start() {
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

  Future<void> _runChecks() async {
    if (_checking) return;
    _checking = true;
    try {
      try {
        if (await VmFingerprint.isDetected()) {
          _trigger(SecurityBlockReason.virtualMachine);
          return;
        }
      } catch (_) {}

      try {
        if (TamperGuard.isDebuggerAttached()) {
          _trigger(SecurityBlockReason.debugger);
          return;
        }
      } catch (_) {}

      try {
        if (await TamperGuard.isFridaDetected()) {
          _trigger(SecurityBlockReason.instrumentation);
          return;
        }
      } catch (_) {}

      // 🔒 [الجزء 2] بترجّع (اسم، مسار) أول DLL غير موثوق، أو null لو مفيش.
      // بنسجّل الاسم والمسار كـ breadcrumb قبل الحظر عشان لو طلع false
      // positive كتير عند المستخدمين، يبان في CrashReporter أي DLL بالظبط
      // وتضاف لقائمة الاستثناءات في TamperGuard بدل ما تتخمّن.
      try {
        final untrusted = TamperGuard.hasUntrustedModule();
        if (untrusted != null) {
          CrashReporter.instance
              .log('untrusted_module: ${untrusted.$1} @ ${untrusted.$2}');
          _trigger(SecurityBlockReason.untrustedModule);
          return;
        }
      } catch (_) {}

      try {
        if (TamperGuard.isKnownToolRunning()) {
          _trigger(SecurityBlockReason.knownTool);
          return;
        }
      } catch (_) {}

      // 🔒 [الجزء 1] التأكد إن حماية منع التسجيل لسه شغالة (وإعادة تطبيقها لو
      // اتشالت). null = مفيش حكم → fail-open زي باقي الفحوصات.
      try {
        final protected = Win32Bindings.verifyScreenCaptureProtection();
        if (protected == false) {
          _captureLostStreak++;
          if (_captureLostStreak >= 2) {
            _trigger(SecurityBlockReason.captureProtectionLost);
            return;
          }
        } else {
          _captureLostStreak = 0;
        }
      } catch (_) {}

      // كل الفحوصات سليمة: لو كانت الحالة محظورة من محاولة سابقة، نرفعها.
      blocked.value = null;
    } finally {
      _checking = false;
    }
  }

  void _trigger(SecurityBlockReason reason) {
    // تسجيل صامت فقط — مفيش أي نص بيفضح السبب في واجهة المستخدم.
    CrashReporter.instance.recordError(
      'security_check_triggered',
      StackTrace.current,
      reason: 'kind=${reason.name}',
      fatal: false,
    );
    blocked.value = reason;
  }
}
