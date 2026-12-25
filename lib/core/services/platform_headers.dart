import 'package:flutter/services.dart';

/// الهيدرز اللي نسخة Windows ترسلها مع كل طلب إلى السيرفر.
///
/// - `x-app-secret`: القيمة بتوصل من كود native (windows/runner/
///   app_secret_channel.cpp) عبر MethodChannel، مش من Dart خالص. الـ secret
///   المُعمّى (hex بعد XOR) ومفتاح الفك **موجودان في الكود الأصلي native
///   بس**، ومبيوصلوش لأي ملف Dart ولا حتى في صورة مُعمّاة.
///
/// 🔒 [حماية الذاكرة - بند 1] القيمة **متتخزنش في أي static field طويل
/// العمر**. قبل كده كانت بتتجاب مرة واحدة عند `initFromNative()` وتقعد في
/// `_cachedSecret` نص صريح في الـ Dart heap طول عمر التطبيق — أي memory
/// dump في أي لحظة كان هياخدها فورًا. دلوقتي كل مستهلك (ApiClient
/// interceptor، أو شاشة محتاجة هيدرز صور) بيطلب [fresh] وقت الحاجة بس،
/// بيستخدم الناتج فورًا، ومبيحتفظش بيه بعد كده. التكلفة: round-trip إضافي
/// على الـ MethodChannel لكل استدعاء — رخيص جدًا مقارنة بالفايدة. ده بيقلل
/// "النافذة الزمنية" اللي ممكن تتصطاد فيها القيمة (من "طول عمر التطبيق"
/// لـ "لحظة الطلب نفسه")، مش بيقفلها خالص: أي قيمة بتستخدمها Dio فعليًا
/// لازم تتحول نص صريح في اللحظة اللي بتتحط فيها في الـ HTTP header، وده حد
/// مش ممكن نتجاوزه من غير ما السر يسيب الـ native layer خالص (تغيير
/// معماري أكبر — راجع ملاحظة main.dart).
///
/// 🔒 [حماية الذاكرة - device id] معرّف الجهاز (`x-device-id`) بنفس الأسلوب:
/// متخزّن مشفّر في native (device_id_store.cpp)، وبيجي مع الهيدرز في نفس
/// النداء بدل ما يتحفظ في static في Dart.
///
/// شاشات زي exam_result_screen / exam_view_screen / flashcard_study_screen
/// بتحتاج الهيدرز sync (CachedNetworkImage.httpHeaders مش بتاخد Future)،
/// فبتجيبها [fresh] مرة واحدة وقت فتح الشاشة (مش عند كل API call) وتخزّنها
/// في instance field بيتمسح مع الشاشة نفسها عند الإغلاق — نافذة زمنية
/// بعمر الشاشة، مش بعمر التطبيق كله.
class PlatformHeaders {
  PlatformHeaders._();

  static const MethodChannel _channel =
      MethodChannel('medaad/windows_security');
  static const String platform = 'windows';

  /// فحص تشخيصي وقت الإقلاع فقط (main.dart): يتأكد إن القناة شغّالة ومعاها
  /// قيمة، ويرجّع النتيجة للّوج بس. **مابيخزنش** السر نفسه في أي مكان.
  static Future<bool> verifyNativeChannel() async {
    try {
      final result = await _channel.invokeMethod<String>('getAppSecret');
      return result != null && result.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  /// الهيدرز الأساسية (x-app-secret + x-platform) طازة من native، ومعاهم
  /// `x-device-id` لو [withDeviceId] = true ومعرّف الجهاز متفعّل في native
  /// (اتحسب عن طريق `WindowsDeviceId.ensure/resolve`). كله في **نداء واحد**
  /// على الـ MethodChannel (`getRequestHeaders`)، فمفيش round-trip زيادة.
  ///
  /// **لازم تُستخدم فورًا** (تتضاف لهيدرز الطلب) ومتتخزنش في متغيّر طويل
  /// العمر. فشل القناة لأي سبب → x-app-secret = "" (fail-open، زي قبل كده:
  /// الطلب هيترفض بخطأ مصادقة عادي من السيرفر بدل ما يوقف التطبيق).
  static Future<Map<String, String>> fresh({bool withDeviceId = false}) async {
    final out = <String, String>{'x-app-secret': '', 'x-platform': platform};
    try {
      final raw = await _channel.invokeMethod<Map<Object?, Object?>>(
          'getRequestHeaders', withDeviceId);
      if (raw != null) {
        final secret = raw['x-app-secret'];
        if (secret is String) out['x-app-secret'] = secret;
        if (withDeviceId) {
          final id = raw['x-device-id'];
          if (id is String && id.isNotEmpty) out['x-device-id'] = id;
        }
      }
    } catch (_) {
      // fail-open — راجع الكومنت فوق.
    }
    return out;
  }
}
