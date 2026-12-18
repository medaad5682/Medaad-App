class ApiConstants {
  static const String baseUrl = "https://courses.medaad.online";

  /// 🪟 نسخة Windows بتنادي فقط على /api/windows/... — endpoints منفصلة
  /// تمامًا عن endpoints الموبايل، وبـ authHelperWindows منفصل في الباك إند
  /// (بدون أي attestation/Firebase، بس x-app-secret + x-platform).
  static const String apiUrl = "$baseUrl/api/windows";

  /// بديل Crashlytics — endpoint موجود في الباك إند تحت
  /// /api/windows/public/report-client-error (تسجيل في لوج السيرفر بس،
  /// بدون حفظ في قاعدة البيانات).
  static const String clientErrorUrl = "$apiUrl/public/report-client-error";
}
