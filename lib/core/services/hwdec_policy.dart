import 'package:shared_preferences/shared_preferences.dart';

/// سياسة فك ترميز الفيديو (mpv `hwdec`) بحيث تناسب أكبر عدد من الأجهزة.
///
/// الفكرة: مفيش وضع واحد بيشتغل صح على كل الكروت/الدرايفرات، فبنرتّب الأوضاع
/// من الأسرع للأكثر توافقًا، وبنبدأ بالأول، ولو الجهاز بيعاني (شاشة سودا،
/// فريمات بتقع، أو خطأ في الدرايفر) المشغّل بينزل درجة تلقائيًا ويفتكر
/// الاختيار للمرات الجاية على نفس الجهاز.
class HwdecPolicy {
  HwdecPolicy._();

  /// الأوضاع من الأسرع للأكثر توافقًا.
  ///  0) auto-safe   : فك بالكارت بقائمة الـ decoders الموثوقة بس (الأنسب
  ///                   لمعظم الأجهزة، وهو الافتراضي).
  ///  1) d3d11va-copy: فك بالكارت ثم نسخ الفريم للرام — أبطأ شوية لكنه
  ///                   بيتفادى مشاكل الدرايفرات القديمة وكروت Optimus/الهجينة.
  ///  2) no          : فك برمجي بالمعالج (يشتغل على أي جهاز).
  static const List<String> modes = <String>['auto-safe', 'd3d11va-copy', 'no'];

  static const int autoIndex = 0;
  static const int softwareIndex = 2;

  static const String _prefKey = 'player_hwdec_mode_v1';

  /// قراءة الوضع المحفوظ (أو الافتراضي لو مفيش/تالف).
  static Future<int> loadIndex() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(_prefKey);
      final i = saved == null ? -1 : modes.indexOf(saved);
      return i >= 0 ? i : autoIndex;
    } catch (_) {
      return autoIndex;
    }
  }

  static Future<void> saveIndex(int index) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefKey, modes[index.clamp(0, modes.length - 1)]);
    } catch (_) {}
  }
}
