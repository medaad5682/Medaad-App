class ApiConstants {
  static const String baseUrl = "https://medaad.online";
  static const String apiUrl = "$baseUrl/api";

  /// 🪟 Windows فقط: بلاغات الأخطاء (بديل Crashlytics). الـ endpoint يُضاف في
  /// الباك إند لاحقاً؛ لو لم يكن موجوداً يتوقف الإرسال تلقائياً ولا يتأثر
  /// التطبيق (راجع CrashReporter).
  static const String clientErrorUrl = "$apiUrl/public/report-client-error";
}
