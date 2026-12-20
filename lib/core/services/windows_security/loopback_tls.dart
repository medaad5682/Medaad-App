// 🔒 تشفير الوصلة المحلية بين المشغّل (libmpv) وبروكسي الفيديو بـ TLS.
//
// ليه: الوصلة دي كانت HTTP عادي على 127.0.0.1، فأي sniffer على loopback
// (Wireshark + Npcap) كان بيشوف المقاطع والقوائم والمفتاح نصًا واضحًا.
//
// إزاي: شهادة ECDSA P-256 (self-signed لـ 127.0.0.1). لأنها EC، الـ TLS مش
// ممكن يستخدم تبادل مفاتيح RSA ثابت، فكل الجلسات ECDHE = forward secrecy: حتى
// لو حد استخرج المفتاح الخاص من الـ exe، الحزم الملتقطة ما تتفكش. المفتاح
// الخاص هنا مش سر بالمعنى التقليدي (الهدف منع الالتقاط السلبي مش انتحال هوية
// خادم)، والمشغّل بيتجاوز التحقق من الشهادة (tls-verify=no) للوصلة دي بس.
//
// ⚠️ ده لازم يتجرّب على جهاز Windows فعلي (libmpv + media_kit) — راجع
// SecurityPolicy.proxyTls لمفتاح الإيقاف.
library;

import 'dart:io';
import 'dart:convert';

const String _certPem = '''-----BEGIN CERTIFICATE-----
MIIBozCCAUmgAwIBAgIUWeYRwKFTl5Et7s97CrsaffYpOV0wCgYIKoZIzj0EAwIw
FDESMBAGA1UEAwwJMTI3LjAuMC4xMB4XDTI2MTIyMDE4Mzc1MloXDTQ2MTIxNTE4
Mzc1MlowFDESMBAGA1UEAwwJMTI3LjAuMC4xMFkwEwYHKoZIzj0CAQYIKoZIzj0D
AQcDQgAEVxZrthrXKosLq+gc7MF4xm6ZELPK73fkbQ1ZqWIFix9Bbw+aNGuLGjtV
x6GM3d1G6SR9Oauhu5aBWRNCPGIicaN5MHcwHQYDVR0OBBYEFBfiokojliteDhoV
SftjnSUJBvHmMB8GA1UdIwQYMBaAFBfiokojliteDhoVSftjnSUJBvHmMA8GA1Ud
EwEB/wQFMAMBAf8wDwYDVR0RBAgwBocEfwAAATATBgNVHSUEDDAKBggrBgEFBQcD
ATAKBggqhkjOPQQDAgNIADBFAiAKTJAZhezHKrXFEBjn95QgHnohRIQQ+8fwRNYo
kI7cDwIhAIMpQfE6E0f9775scDet9/Ir0Q+d9/hSCx7EmVazYolH
-----END CERTIFICATE-----
''';

const String _keyPem = '''-----BEGIN PRIVATE KEY-----
MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgt9OQQkyaD4ZPWrlh
Ui3nGsG9bZAwCTqkLVQiYFHzfV+hRANCAARXFmu2Gtcqiwur6BzswXjGbpkQs8rv
d+RtDVmpYgWLH0FvD5o0a4saO1XHoYzd3UbpJH05q6G7loFZE0I8YiJx
-----END PRIVATE KEY-----
''';

class LoopbackTls {
  LoopbackTls._();

  /// SecurityContext للخادم المحلي. بيرمي استثناء لو الشهادة/المفتاح مش مقبولين
  /// (والمستدعي بيرجع للـ HTTP العادي).
  static SecurityContext serverContext() {
    final ctx = SecurityContext(withTrustedRoots: false);
    ctx.useCertificateChainBytes(utf8.encode(_certPem));
    ctx.usePrivateKeyBytes(utf8.encode(_keyPem));
    return ctx;
  }
}
