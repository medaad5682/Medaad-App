import 'package:flutter/services.dart';

/// الهيدرز الثابتة التي ترسلها نسخة Windows مع كل طلب إلى السيرفر.
///
/// - `x-app-secret`: القيمة بتوصل من كود native (windows/runner/
///   app_secret_channel.cpp) عبر MethodChannel، مش من Dart خالص. الـ secret
///   المُعمّى (hex بعد XOR) ومفتاح الفك **موجودان في الكود الأصلي native
///   بس**، ومبيوصلوش لأي ملف Dart ولا حتى في صورة مُعمّاة. القيمة المُعمّاة
///   نفسها بتتولد بتشغيل `tool/encode_secret.dart` محليًا مرة واحدة،
///   وناتجها هو اللي يتحط في GitHub Secret باسم WINDOWS_APP_SECRET، واللي
///   بدوره بيوصل لكود الـ C++ وقت البناء عبر CMake (راجع
///   windows/runner/CMakeLists.txt) — مش عبر --dart-define خالص.
/// - `x-platform`: دائماً `windows` ليميّز السيرفر هذه النسخة عن الموبايل.
class PlatformHeaders {
  PlatformHeaders._();

  static const MethodChannel _channel =
      MethodChannel('medaad/windows_security');
  static const String platform = 'windows';

  static String? _cachedSecret;

  /// تُستدعى مرة واحدة عند بدء التطبيق (main.dart) قبل أي طلب API. بتاخد
  /// القيمة من native وتخزّنها في الذاكرة عشان `appSecret` تفضل متزامنة
  /// (sync) زي ما كانت، من غير ما كل استدعاء API ينتظر رحلة MethodChannel.
  static Future<void> initFromNative() async {
    try {
      final result = await _channel.invokeMethod<String>('getAppSecret');
      _cachedSecret = result ?? '';
    } catch (_) {
      // فشل القناة الأصلية لأي سبب: fail-open بقيمة فاضية (بدل ما نوقف
      // تهيئة التطبيق كله) — الطلبات هتفشل بخطأ مصادقة عادي من السيرفر،
      // وده بيبين المشكلة بوضوح بدل ما يكسر الإقلاع.
      _cachedSecret = '';
    }
  }

  static String get appSecret => _cachedSecret ?? '';

  /// تُدمج في أي طلب (Dio أو CachedNetworkImage.httpHeaders).
  static Map<String, String> get base => <String, String>{
        'x-app-secret': appSecret,
        'x-platform': platform,
      };
}
