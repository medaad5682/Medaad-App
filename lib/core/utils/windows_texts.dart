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
}
