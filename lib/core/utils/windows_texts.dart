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

  static String virtualAudioDevice(BuildContext context) => _isArabic(context)
      ? 'جهاز الصوت الحالي كارت صوت وهمي. اختر السماعات أو سماعة الأذن من إعدادات الصوت ثم اضغط إعادة المحاولة.'
      : 'The current audio device is a virtual sound card. Select your speakers or headphones in Sound settings, then press Retry.';

  static String deviceIdUnavailable(BuildContext context) => _isArabic(context)
      ? 'تعذّر تحديد هوية هذا الجهاز بشكل ثابت. أعد تشغيل التطبيق، وإن استمرت المشكلة تواصل مع الدعم.'
      : 'Could not determine a stable identity for this device. Restart the app, and contact support if the problem persists.';

  static String exclusiveAudioUnavailable(BuildContext context) =>
      _isArabic(context)
          ? 'تعذّر تشغيل الصوت. اقفل البرامج التي تستخدم الصوت، وفعّل "السماح للتطبيقات بالتحكم الحصري" في خصائص جهاز الصوت، ثم أعد المحاولة.'
          : 'Audio could not start. Close other apps using sound, enable "Allow applications to take exclusive control" in the sound device properties, then retry.';
}
