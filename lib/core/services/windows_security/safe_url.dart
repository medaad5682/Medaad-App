// 🔒 [المرحلة 1 - بند 5] قفل رابط التحديث.
//
// رابط التحديث (`store_url` / `download_url`) جاي من السيرفر (ولوحة الأدمن
// بتتحكم فيه)، فلو السيرفر أو الحساب اتخترق، الرابط ده كان هيتفتح في
// المتصفح من غير أي فحص. دلوقتي بنقبل بس: https + مضيف من القائمة المسموحة.
library;

import '../../constants/api_constants.dart';

class SafeUrl {
  SafeUrl._();

  /// دومينات إضافية مسموح تحميل التحديث منها (غير دومين الـ API نفسه).
  /// ⚠️ لو بتوزّع الـ .exe من مكان تاني (GitHub Releases مثلًا، أو دومين
  /// تحميل مخصص)، ضيف المضيف هنا بالظبط. مطابقة تامة للمضيف أو لأي subdomain
  /// تحته.
  static const List<String> extraAllowedHosts = <String>[
    // 'github.com',
    // 'download.medaad.online',
  ];

  static List<String> get _allowedHosts {
    final hosts = <String>[];
    final apiHost = Uri.tryParse(ApiConstants.baseUrl)?.host.toLowerCase();
    if (apiHost != null && apiHost.isNotEmpty) {
      hosts.add(apiHost);
      // الدومين الأساسي (courses.medaad.online -> medaad.online) عشان أي
      // subdomain رسمي للتحميل يشتغل من غير تعديل هنا.
      final parts = apiHost.split('.');
      if (parts.length >= 3) hosts.add(parts.sublist(1).join('.'));
    }
    hosts.addAll(extraAllowedHosts.map((h) => h.toLowerCase()));
    return hosts;
  }

  /// بيرجّع الـ Uri لو الرابط آمن، وإلا null.
  static Uri? parseUpdateUrl(String? raw) {
    if (raw == null) return null;
    final value = raw.trim();
    if (value.isEmpty) return null;

    final uri = Uri.tryParse(value);
    if (uri == null) return null;
    if (!uri.isScheme('https')) return null; // https فقط
    if (uri.userInfo.isNotEmpty) return null; // https://good.com@evil.com
    if (uri.hasPort && uri.port != 443) return null;

    final host = uri.host.toLowerCase();
    if (host.isEmpty) return null;

    final ok = _allowedHosts.any((h) => host == h || host.endsWith('.$h'));
    return ok ? uri : null;
  }
}
