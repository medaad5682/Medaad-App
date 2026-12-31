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

  static String localStorageUnavailable(BuildContext context) => _isArabic(context)
      ? 'خطأ في الوصول لملفات التطبيق، أعد المحاولة وإذا استمرت المشكلة تواصل مع الدعم الفني.'
      : 'Error accessing the app files. Please retry, and contact technical support if the problem persists.';

  static String exclusiveAudioUnavailable(BuildContext context) =>
      _isArabic(context)
          ? 'تعذّر تشغيل الصوت. اقفل البرامج التي تستخدم الصوت، وفعّل "السماح للتطبيقات بالتحكم الحصري" في خصائص جهاز الصوت، ثم أعد المحاولة.'
          : 'Audio could not start. Close other apps using sound, enable "Allow applications to take exclusive control" in the sound device properties, then retry.';

  static String audioUnderrunHelp(BuildContext context) => _isArabic(context)
      ? 'الصوت بيقطّع على جهاز الصوت ده رغم تجربة كل الإعدادات الممكنة. جرّب سماعات أو جهاز صوت تاني، أو حدّث درايفر الصوت أو أعد تثبيته، واقفل أي برنامج تاني بيستخدم الصوت، ثم أعد فتح الفيديو. لو المشكلة فضلت تواصل مع الدعم الفني.'
      : 'Audio keeps stuttering on this sound device even after trying every available setting. Try different speakers or headphones, update or reinstall the audio driver, and close other apps that use sound, then reopen the video. If the problem continues, contact technical support.';

  // ── 🎞️ فك ترميز الفيديو (hwdec) ──
  static String hwdecTitle(BuildContext context, String modeLabel) =>
      _isArabic(context)
          ? 'فك ترميز الفيديو: $modeLabel'
          : 'Video decoding: $modeLabel';

  /// [i] = فهرس الوضع في HwdecPolicy.modes (0 تلقائي، 1 توافق، 2 برمجي).
  static String hwdecModeLabel(BuildContext context, int i) {
    final ar = _isArabic(context);
    switch (i) {
      case 0:
        return ar ? 'تلقائي (موصى به)' : 'Automatic (recommended)';
      case 1:
        return ar ? 'توافق' : 'Compatibility';
      default:
        return ar ? 'برمجي (بالمعالج)' : 'Software (CPU)';
    }
  }

  static String hwdecModeHint(BuildContext context, int i) {
    final ar = _isArabic(context);
    switch (i) {
      case 0:
        return ar
            ? 'أسرع وأخف على الجهاز، ويناسب معظم الأجهزة'
            : 'Fastest and lightest; works on most devices';
      case 1:
        return ar
            ? 'لو الفيديو بيقطّع أو شاشته سودا مع الوضع التلقائي'
            : 'Use if video stutters or shows a black screen in Automatic';
      default:
        return ar
            ? 'يشتغل على أي جهاز لكنه يستهلك المعالج أكتر'
            : 'Works on any device but uses more CPU';
    }
  }

  static String hwdecSwitched(BuildContext context) => _isArabic(context)
      ? 'تم التبديل لوضع فك ترميز أكثر توافقًا'
      : 'Switched to a more compatible decoding mode';
}
