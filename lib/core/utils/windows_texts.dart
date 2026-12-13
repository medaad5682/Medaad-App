import 'package:flutter/widgets.dart';

/// نصوص خاصة بنسخة Windows فقط (ثنائية اللغة عربي/إنجليزي حسب لغة التطبيق)،
/// حتى لا نحتاج لتعديل ملفات ARB والملفات المولّدة منها.
class WindowsTexts {
  WindowsTexts._();

  static bool _isArabic(BuildContext context) =>
      Localizations.localeOf(context).languageCode == 'ar';

  static String teacherAccountUnsupported(BuildContext context) =>
      _isArabic(context)
          ? 'حسابات المدرسين غير مدعومة في نسخة Windows. استخدم تطبيق الهاتف أو لوحة التحكم.'
          : 'Teacher accounts are not supported in the Windows app. Please use the mobile app or the dashboard.';

  static String youtubeUnavailable(BuildContext context) => _isArabic(context)
      ? 'مشغل YouTube غير متاح على نسخة Windows. اختر مشغلاً آخر أو شاهد هذا الدرس من تطبيق الهاتف.'
      : 'The YouTube player is not available in the Windows app. Choose another player or watch this lesson on the mobile app.';

  static String noPlayableSource(BuildContext context) => _isArabic(context)
      ? 'لا يوجد مصدر تشغيل مدعوم لهذا الدرس على نسخة Windows.'
      : 'This lesson has no playback source supported on Windows.';
}
