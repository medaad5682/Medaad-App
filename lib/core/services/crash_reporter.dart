import 'dart:async';
import 'dart:collection';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../constants/api_constants.dart';
import 'api_client.dart';

/// بديل Firebase Crashlytics في نسخة Windows: يرسل الأخطاء إلى السيرفر.
///
/// الواجهة مطابقة لما كان مستخدماً من Crashlytics (log / recordError /
/// recordFlutterFatalError / setCustomKey) حتى لا تتغير نقاط الاستدعاء.
///
/// لا يرمي استثناءً أبداً، ولا يُبلّغ عن أخطائه هو (منعاً للحلقات). حمايات:
///  - حدّ أقصى 5 بلاغات في الدقيقة.
///  - تجاهل البلاغ المكرر (نفس الرسالة + أول سطر من الـ stack) لمدة دقيقة.
///  - لو فشل الإرسال 3 مرات متتالية (مثلاً الـ endpoint غير موجود بعد) يتوقف
///    الإرسال 10 دقائق ثم يعاود المحاولة.
///
/// الـ endpoint: [ApiConstants.clientErrorUrl] (POST، JSON):
///   platform, app_version, fatal, message, reason, stack, breadcrumbs[],
///   custom_keys{}, occurred_at
/// الهوية (JWT و x-device-id) تصل تلقائياً من هيدرز ApiClient.
class CrashReporter {
  CrashReporter._();
  static final CrashReporter instance = CrashReporter._();

  static const int _maxBreadcrumbs = 30;
  static const int _maxReportsPerWindow = 5;
  static const Duration _window = Duration(minutes: 1);
  static const Duration _dedupeWindow = Duration(minutes: 1);
  static const int _failuresBeforePause = 3;
  static const Duration _pauseDuration = Duration(minutes: 10);
  // 🩺 حدود البيانات التشخيصية الإضافية (extra) لبلاغ واحد.
  static const int _maxExtraKeys = 24;
  static const int _maxExtraValueLength = 2200;

  final Queue<String> _breadcrumbs = Queue<String>();
  final Map<String, String> _customKeys = <String, String>{};
  final List<DateTime> _recentSends = <DateTime>[];
  final Map<String, DateTime> _recentFingerprints = <String, DateTime>{};
  int _consecutiveFailures = 0;
  DateTime? _pausedUntil;
  bool _sending = false;
  String? _appVersion;

  /// أثر نصي يُرفق مع أي بلاغ لاحق (آخر 30 سطراً).
  Future<void> log(String message) async {
    _breadcrumbs.addLast('${DateTime.now().toIso8601String()} $message');
    while (_breadcrumbs.length > _maxBreadcrumbs) {
      _breadcrumbs.removeFirst();
    }
  }

  Future<void> setCustomKey(String key, Object value) async {
    _customKeys[key] = value.toString();
  }

  Future<void> recordFlutterFatalError(FlutterErrorDetails details) {
    return recordError(
      details.exception,
      details.stack,
      reason: details.library,
      fatal: true,
    );
  }

  Future<void> recordError(
    dynamic exception,
    StackTrace? stack, {
    dynamic reason,
    bool fatal = false,
    Iterable<Object> information = const <Object>[],
    bool? printDetails,
    // 🩺 مفاتيح تشخيصية تتبعت مع البلاغ ده بس (بتتدمج في custom_keys ومش
    // بتفضل في الـ _customKeys العامة). [dedupeKey] بيفرّق بلاغين نفس رسالتهم
    // عشان فلتر التكرار (دقيقة) ما يبلعش التاني.
    Map<String, String>? extra,
    String? dedupeKey,
  }) async {
    try {
      debugPrint('⚠️ [CrashReporter] ${fatal ? 'FATAL' : 'error'}: $exception'
          '${reason != null ? ' | $reason' : ''}');
      if (extra != null && extra.isNotEmpty) {
        debugPrint('⚠️ [CrashReporter] extra: $extra');
      }
      if (extra != null && extra.isNotEmpty) {
        // 🩺 بلاغ تشخيصي: لو فيه إرسال شغّال استنّاه (حد أقصى ~10 ثواني) بدل
        // ما _shouldSend يتجاهل البلاغ.
        for (var i = 0; i < 40 && _sending; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 250));
        }
      }
      if (!_shouldSend(exception, stack, dedupeKey)) return;
      await _send(exception, stack,
          reason: reason, fatal: fatal, extra: extra);
    } catch (_) {
      // لا نبلّغ عن أخطاء المُبلِّغ نفسه
    }
  }

  bool _shouldSend(dynamic exception, StackTrace? stack, [String? dedupeKey]) {
    final now = DateTime.now();

    final pausedUntil = _pausedUntil;
    if (pausedUntil != null) {
      if (now.isBefore(pausedUntil)) return false;
      _pausedUntil = null;
      _consecutiveFailures = 0;
    }
    if (_sending) return false;

    _recentSends.removeWhere((t) => now.difference(t) > _window);
    if (_recentSends.length >= _maxReportsPerWindow) return false;

    _recentFingerprints
        .removeWhere((_, t) => now.difference(t) > _dedupeWindow);
    final firstStackLine = (stack?.toString() ?? '').split('\n').first;
    final fingerprint =
        '${exception.toString()}|$firstStackLine|${dedupeKey ?? ''}';
    if (_recentFingerprints.containsKey(fingerprint)) return false;
    _recentFingerprints[fingerprint] = now;

    _recentSends.add(now);
    return true;
  }

  Future<void> _send(
    dynamic exception,
    StackTrace? stack, {
    dynamic reason,
    required bool fatal,
    Map<String, String>? extra,
  }) async {
    _sending = true;
    try {
      final customKeys = Map<String, String>.of(_customKeys);
      if (extra != null) {
        var n = 0;
        for (final e in extra.entries) {
          if (n++ >= _maxExtraKeys) break;
          customKeys[e.key] = _clip(e.value, _maxExtraValueLength);
        }
      }
      final payload = <String, dynamic>{
        'platform': 'windows',
        'app_version': await _version(),
        'fatal': fatal,
        'message': _clip(exception.toString(), 1000),
        'reason': reason == null ? null : _clip(reason.toString(), 500),
        'stack': stack == null ? null : _clip(stack.toString(), 6000),
        'breadcrumbs': _breadcrumbs.toList(),
        'custom_keys': customKeys,
        'occurred_at': DateTime.now().toUtc().toIso8601String(),
      };

      final response = await ApiClient.instance.post(
        ApiConstants.clientErrorUrl,
        data: payload,
        options: Options(
          sendTimeout: const Duration(seconds: 8),
          receiveTimeout: const Duration(seconds: 8),
          validateStatus: (_) => true,
        ),
      );

      final code = response.statusCode ?? 0;
      if (code >= 200 && code < 300) {
        _consecutiveFailures = 0;
      } else {
        _registerFailure();
      }
    } catch (_) {
      _registerFailure();
    } finally {
      _sending = false;
    }
  }

  void _registerFailure() {
    _consecutiveFailures++;
    if (_consecutiveFailures >= _failuresBeforePause) {
      _pausedUntil = DateTime.now().add(_pauseDuration);
    }
  }

  Future<String> _version() async {
    final cached = _appVersion;
    if (cached != null) return cached;
    try {
      final info = await PackageInfo.fromPlatform();
      return _appVersion = '${info.version}+${info.buildNumber}';
    } catch (_) {
      return 'unknown';
    }
  }

  String _clip(String s, int max) =>
      s.length <= max ? s : s.substring(0, max);
}
