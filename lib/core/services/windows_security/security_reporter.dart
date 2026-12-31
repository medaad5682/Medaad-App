// 🔒 [المرحلة 1 - بند 4] تقارير أحداث الأمان.
//
// بيبعت للسيرفر (عبر CrashReporter ونفس الـ endpoint: report-client-error)
// كود الحدث + تفصيلة قصيرة (اسم الأداة أو الـ DLL) من غير أي بيانات شخصية.
// الهدف إنك تشوف الـ false positives ومحاولات التحايل الفعلية قبل ما تشدّد
// الحظر (خصوصًا في فترة "تقارير فقط").
//
// كل (حدث + تفصيلة) بيتبعت مرة واحدة بس في الجلسة، عشان الفحص الدوري ما
// يغرقش السيرفر بنفس البلاغ كل 5 ثواني.
library;

import '../crash_reporter.dart';
import 'security_config.dart';
import 'security_log.dart';

class SecurityReporter {
  SecurityReporter._();

  static final Set<String> _sent = <String>{};

  /// أحداث معلوماتية (نجاح أو خطوة استرجاع): بتتسجّل في SecurityLog المحلي بس
  /// ومابتتبعتش للسيرفر. الفشل النهائي ليه حدث تاني بيتبعت عادي.
  static const Set<String> _infoOnly = <String>{
    'audio_exclusive_buffer_probe',
    'audio_exclusive_buffer_fallback',
    'audio_exclusive_default_pass',
    'audio_exclusive_profile_ok',
    'audio_exclusive_fallback_ok',
  };

  /// [event] اسم قصير ثابت (مثال: `known_tool`, `untrusted_module`).
  /// [detail] اسم الأداة/الملف فقط — بدون مسارات كاملة (فيها اسم المستخدم).
  /// [enforced] false = الحدث اتسجّل بس (وضع تقارير فقط) ومحدّش اتحظر بسببه.
  /// [checkId] الفحص التابع له الحدث (من لوحة التحكم): لو التقارير مقفولة له، أو
  /// المفتاح العام للتقارير مقفول، مفيش بلاغ بيتبعت. بدون checkId = المفتاح
  /// العام بس.
  /// [extra] 🩺 بيانات تشخيصية مفصّلة (اسم المفتاح → قيمة) بتتبعت مع البلاغ ده
  /// بس داخل custom_keys (كل قيمة بتتنضّف من مسارات المستخدم وبتتقصّ).
  /// [dedupeKey] لو عايز نفس (حدث + تفصيلة) يتبعت أكتر من مرة (مثلاً رقم
  /// المحاولة) بدل مرة واحدة في الجلسة.
  static void report(
    String event, {
    String? detail,
    bool enforced = true,
    String? checkId,
    Map<String, String>? extra,
    String? dedupeKey,
  }) {
    try {
      final cfg = SecurityConfig.instance;
      final allowed =
          checkId == null ? cfg.reportsEnabled : cfg.reports(checkId);
      if (!allowed) {
        SecurityLog.write('report',
            'suppressed by server config event=$event check=${checkId ?? '-'}');
        return;
      }
      final safeDetail = detail == null ? null : sanitize(detail);
      final key = '$event|${safeDetail ?? ''}|$enforced|${dedupeKey ?? ''}';
      final firstTime = _sent.add(key);
      SecurityLog.write('report',
          '${firstTime ? 'SENT' : 'dup-skipped'} event=$event detail=${safeDetail ?? '-'} enforced=$enforced extraKeys=${extra?.length ?? 0}');
      if (!firstTime || _infoOnly.contains(event)) return;
      CrashReporter.instance.recordError(
        'security_event:$event',
        null,
        reason: '${safeDetail ?? '-'} | enforced=$enforced',
        fatal: false,
        extra: extra?.map((k, v) => MapEntry(k, sanitizeLong(v))),
        dedupeKey: dedupeKey,
      );
    } catch (_) {
      // التقارير ما بتكسرش أي حاجة.
    }
  }

  /// بيشيل اسم مستخدم ويندوز من أي مسار قبل ما يتبعت.
  /// `C:\Users\Ahmed\Desktop\x.dll` -> `%USERPROFILE%\Desktop\x.dll`
  static String sanitize(String input) {
    var s = input.replaceAllMapped(
      RegExp(r'[A-Za-z]:\\Users\\[^\\]+', caseSensitive: false),
      (_) => r'%USERPROFILE%',
    );
    if (s.length > 200) s = s.substring(0, 200);
    return s;
  }

  /// 🩺 نفس [sanitize] بس لقيم التشخيص الطويلة (حد أقصى [max] حرف).
  static String sanitizeLong(String input, {int max = 2200}) {
    var s = input.replaceAllMapped(
      RegExp(r'[A-Za-z]:\\Users\\[^\\]+', caseSensitive: false),
      (_) => r'%USERPROFILE%',
    );
    if (s.length > max) s = s.substring(0, max);
    return s;
  }
}
