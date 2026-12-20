import 'dart:io';
import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:dio/io.dart'; // ✅ مكتبة محول Dio المطلوبة للـ Pinning
import 'platform_headers.dart'; // 🪟 x-app-secret (خاص بـ Windows) + x-platform
import 'storage_service.dart';
import 'windows_device_id.dart';

// ✅ 1. الشهادات الجذرية (Self-signed Roots) طويلة الأمد
// تغطي جميع الدومينات:
//   - medaad.online                -> GTS Root R4  (Google Trust Services)
//   - courses.medaad.online        -> ISRG Root X1 (Let's Encrypt)
//   - medaad.aw478260.dpdns.org    -> ISRG Root X1 (Let's Encrypt)
//   - courses.aw478260.dpdns.org   -> ISRG Root X1 (Let's Encrypt)

// GTS Root R4 — صالحة حتى: Jun 22, 2036
const String gtsRootR4 = """-----BEGIN CERTIFICATE-----
MIICCTCCAY6gAwIBAgINAgPlwGjvYxqccpBQUjAKBggqhkjOPQQDAzBHMQswCQYD
VQQGEwJVUzEiMCAGA1UEChMZR29vZ2xlIFRydXN0IFNlcnZpY2VzIExMQzEUMBIG
A1UEAxMLR1RTIFJvb3QgUjQwHhcNMTYwNjIyMDAwMDAwWhcNMzYwNjIyMDAwMDAw
WjBHMQswCQYDVQQGEwJVUzEiMCAGA1UEChMZR29vZ2xlIFRydXN0IFNlcnZpY2Vz
IExMQzEUMBIGA1UEAxMLR1RTIFJvb3QgUjQwdjAQBgcqhkjOPQIBBgUrgQQAIgNi
AATzdHOnaItgrkO4NcWBMHtLSZ37wWHO5t5GvWvVYRg1rkDdc/eJkTBa6zzuhXyi
QHY7qca4R9gq55KRanPpsXI5nymfopjTX15YhmUPoYRlBtHci8nHc8iMai/lxKvR
HYqjQjBAMA4GA1UdDwEB/wQEAwIBhjAPBgNVHRMBAf8EBTADAQH/MB0GA1UdDgQW
BBSATNbrdP9JNqPV2Py1PsVq8JQdjDAKBggqhkjOPQQDAwNpADBmAjEA6ED/g94D
9J+uHXqnLrmvT/aDHQ4thQEd0dlq7A/Cr8deVl5c1RxYIigL9zC2L7F8AjEA8GE8
p/SgguMh1YQdc4acLa/KNJvxn7kjNuK8YAOdgLOaVsjh4rsUecrNIdSUtUlD
-----END CERTIFICATE-----""";

// ISRG Root X1 — صالحة حتى: Jun 4, 2035  (⚠️ أقرب تاريخ انتهاء — حدّث التطبيق قبله)
const String isrgRootX1 = """-----BEGIN CERTIFICATE-----
MIIFazCCA1OgAwIBAgIRAIIQz7DSQONZRGPgu2OCiwAwDQYJKoZIhvcNAQELBQAw
TzELMAkGA1UEBhMCVVMxKTAnBgNVBAoTIEludGVybmV0IFNlY3VyaXR5IFJlc2Vh
cmNoIEdyb3VwMRUwEwYDVQQDEwxJU1JHIFJvb3QgWDEwHhcNMTUwNjA0MTEwNDM4
WhcNMzUwNjA0MTEwNDM4WjBPMQswCQYDVQQGEwJVUzEpMCcGA1UEChMgSW50ZXJu
ZXQgU2VjdXJpdHkgUmVzZWFyY2ggR3JvdXAxFTATBgNVBAMTDElTUkcgUm9vdCBY
MTCCAiIwDQYJKoZIhvcNAQEBBQADggIPADCCAgoCggIBAK3oJHP0FDfzm54rVygc
h77ct984kIxuPOZXoHj3dcKi/vVqbvYATyjb3miGbESTtrFj/RQSa78f0uoxmyF+
0TM8ukj13Xnfs7j/EvEhmkvBioZxaUpmZmyPfjxwv60pIgbz5MDmgK7iS4+3mX6U
A5/TR5d8mUgjU+g4rk8Kb4Mu0UlXjIB0ttov0DiNewNwIRt18jA8+o+u3dpjq+sW
T8KOEUt+zwvo/7V3LvSye0rgTBIlDHCNAymg4VMk7BPZ7hm/ELNKjD+Jo2FR3qyH
B5T0Y3HsLuJvW5iB4YlcNHlsdu87kGJ55tukmi8mxdAQ4Q7e2RCOFvu396j3x+UC
B5iPNgiV5+I3lg02dZ77DnKxHZu8A/lJBdiB3QW0KtZB6awBdpUKD9jf1b0SHzUv
KBds0pjBqAlkd25HN7rOrFleaJ1/ctaJxQZBKT5ZPt0m9STJEadao0xAH0ahmbWn
OlFuhjuefXKnEgV4We0+UXgVCwOPjdAvBbI+e0ocS3MFEvzG6uBQE3xDk3SzynTn
jh8BCNAw1FtxNrQHusEwMFxIt4I7mKZ9YIqioymCzLq9gwQbooMDQaHWBfEbwrbw
qHyGO0aoSCqI3Haadr8faqU9GY/rOPNk3sgrDQoo//fb4hVC1CLQJ13hef4Y53CI
rU7m2Ys6xt0nUW7/vGT1M0NPAgMBAAGjQjBAMA4GA1UdDwEB/wQEAwIBBjAPBgNV
HRMBAf8EBTADAQH/MB0GA1UdDgQWBBR5tFnme7bl5AFzgAiIyBpY9umbbjANBgkq
hkiG9w0BAQsFAAOCAgEAVR9YqbyyqFDQDLHYGmkgJykIrGF1XIpu+ILlaS/V9lZL
ubhzEFnTIZd+50xx+7LSYK05qAvqFyFWhfFQDlnrzuBZ6brJFe+GnY+EgPbk6ZGQ
3BebYhtF8GaV0nxvwuo77x/Py9auJ/GpsMiu/X1+mvoiBOv/2X/qkSsisRcOj/KK
NFtY2PwByVS5uCbMiogziUwthDyC3+6WVwW6LLv3xLfHTjuCvjHIInNzktHCgKQ5
ORAzI4JMPJ+GslWYHb4phowim57iaztXOoJwTdwJx4nLCgdNbOhdjsnvzqvHu7Ur
TkXWStAmzOVyyghqpZXjFaH3pO3JLF+l+/+sKAIuvtd7u+Nxe5AW0wdeRlN8NwdC
jNPElpzVmbUq4JUagEiuTDkHzsxHpFKVK7q4+63SM1N95R1NbdWhscdCb+ZAJzVc
oyi3B43njTOQ5yOf+1CceWxG1bQVs5ZufpsMljq4Ui0/1lvh+wjChP4kqKOJ2qxq
4RgqsahDYVvTH9w7jXbyLeiNdd8XM2w9U/t7y0Ff/9yi0GE44Za4rF2LN9d11TPA
mRGunUHBcnWEvgJBQl9nJEiU0Zsnvgc/ubhPgXRR4Xq37Z0j4r7g1SgEEzwxA57d
emyPxgcYxn/eR44/KJ4EBs+lVDR3veyJm+kXQ99b21/+jh5Xos1AnX5iItreGCc=
-----END CERTIFICATE-----""";

// قائمة الجذور الموثوقة
const List<String> _trustedRootCerts = [gtsRootR4, isrgRootX1];

/// 🔒 [الجزء 1] true = العميل ده بيتصل مباشرة بالسيرفر ويتجاهل أي proxy جاي من
/// متغيرات البيئة (HTTP_PROXY / HTTPS_PROXY). ده بيقفل طريقة سهلة بتستخدمها
/// أدوات زي mitmproxy / Fiddler لما تتشغّل مع التطبيق بمتغير بيئة.
/// لو طالب واحد على الأقل بيتصل بالإنترنت من خلال proxy بيتحدد بمتغير بيئة
/// (نادر جدًا) وبلّغك إن التطبيق مش بيتصل، غيّرها لـ false.
const bool kForceDirectConnection = true;

class ApiClient {
  // 🔒 [الجزء 3] نفس منطق الـ pinning والاتصال المباشر تحت، لكن كـ HttpClient
  // خام (من غير طبقة Dio) — ده اللي [LocalVideoProxy] بيستخدمه عشان يجيب
  // الفيديو/الصوت بنفسه بدل ما يدّي المشغّل (libmpv) رابط Bunny مباشرة.
  // استخرجناها هنا عشان يبقى فيه نسخة واحدة بس من إعدادات الـ pinning، مش
  // نسختين ممكن يختلفوا مع الوقت.
  static HttpClient createPinnedHttpClient() {
    // دمج كل الشهادات الجذرية في بايتات واحدة (PEM متعدد)
    final List<int> certBytes = utf8.encode(_trustedRootCerts.join('\n'));

    // إنشاء السياق الأمني وإلغاء ثقة النظام (منع الشهادات المزيفة)
    final SecurityContext securityContext =
        SecurityContext(withTrustedRoots: false);

    // إجبار التطبيق على الثقة بهذه الجذور المحددة فقط
    securityContext.setTrustedCertificatesBytes(certBytes);

    final client = HttpClient(context: securityContext);
    // 🔒 [الجزء 1] اتصال مباشر دايمًا (راجع kForceDirectConnection).
    if (kForceDirectConnection) {
      client.findProxy = (_) => 'DIRECT';
    }
    return client;
  }

  // ✅ 2. حماية الـ TLS Certificate Pinning (منع هجمات MITM) — محوّل مشترك
  //    بين العميل الرئيسي و ApiClient.bare.
  static IOHttpClientAdapter _pinnedAdapter() =>
      IOHttpClientAdapter(createHttpClient: createPinnedHttpClient);

  // 🆕 عميل بنفس الـ Pinning ومع هيدرز المنصة فقط (x-app-secret + x-platform)،
  // **بدون** JWT ولا x-device-id. يُستخدم للطلبات العامة قبل تسجيل الدخول
  // (مثل ألوان التطبيق).
  static final Dio bare = Dio()
    ..httpClientAdapter = _pinnedAdapter()
    ..interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          options.headers.addAll(PlatformHeaders.base);
          return handler.next(options);
        },
      ),
    );

  static final Dio _dio = Dio()
    ..httpClientAdapter = _pinnedAdapter()
    // ✅ 3. إضافة الانترسبتورز الخاصة بك (لم تتغير)
    ..interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          // 1. مفتاح التطبيق + المنصة (x-app-secret و x-platform: windows)
          //    يُرسلان مع كل الطلبات. لا يوجد إثبات (Attestation) على Windows.
          options.headers.addAll(PlatformHeaders.base);

          // 2. توكن المستخدم (JWT) ومعرف الجهاز
          try {
            var box = await StorageService.openBox('auth_box');
            final token = box.get('jwt_token');
            // 🔒 المعرّف مش متخزّن على الجهاز: بيتحسب من العتاد ويتحفظ في الذاكرة.
            final deviceId = WindowsDeviceId.current ??
                (token != null
                    ? await WindowsDeviceId.resolve()
                    : box.get('device_id'));

            if (token != null) {
              options.headers['Authorization'] = 'Bearer $token';
            }
            if (deviceId != null) {
              options.headers['x-device-id'] = deviceId;
            }
          } catch (e) {
            // تجاهل الخطأ (يحدث إذا كان المستخدم غير مسجل الدخول)
          }

          // تمرير الطلب بعد حقن جميع الـ Headers
          return handler.next(options);
        },
      ),
    );

  // للوصول إلى المثيل الموحد
  static Dio get instance => _dio;
}
