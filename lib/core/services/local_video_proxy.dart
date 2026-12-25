// 🔒 [الجزء 3] بروكسي محلي (loopback) بين المشغّل (libmpv) وبين فيديوهاتك.
//
// المشكلة: libmpv بيعمل اتصاله بالإنترنت بنفسه (عبر رابط Bunny الموقّع اللي
// بيتدّيله)، من غير ما يعدّي على الـ HttpClient المثبّت (pinning) والمقفول
// (منع الـ proxy) الموجودين في ApiClient. يعني أي أداة MITM بتراقب اتصال
// المشغّل تحديدًا (مش اتصالات Dio) تقدر تشوف رابط الفيديو وتفكّ تشفيره.
//
// الحل: بدل ما ندّي المشغّل رابط Bunny مباشرة، بنشغّل سيرفر صغير على
// 127.0.0.1 بس (مينفعش أي جهاز تاني يوصله)، ومعاه رمز عشوائي لكل جلسة تشغيل.
// بنديله هو للمشغّل بدل الرابط الحقيقي. لما المشغّل يطلب حاجة منه، هو اللي
// فعليًا بيروح يجيبها من Bunny عن طريق [ApiClient.createPinnedHttpClient] —
// نفس القناة المحمية اللي باقي التطبيق بيستخدمها.
//
// ⚠️ تحذير صريح: ده أعقد تعديل في الخطة كلها. بيغيّر طريقة جلب الفيديو نفسها،
// مش مجرد إعداد في عميل موجود. اتكتب من غير جهاز Windows فعلي أجرّب عليه،
// فمحتاج اختبار حقيقي قبل أي استخدام إنتاجي — خصوصًا:
//   • فيديوهات HLS بجودات متعددة (master playlist + عدة variant playlists)
//   • التقديم/الترجيع (seeking) في فيديو طويل
//   • تبديل الجودة أثناء التشغيل
//   • المسار الصوتي الخارجي المنفصل (audioUrl)
// مصمّم يفشل بأمان: [LocalVideoProxy.startFor] بترجع null لو أي خطوة فشلت،
// والشاشة بترجع تلقائيًا تدّي المشغّل الرابط الأصلي مباشرة (السلوك الحالي)
// بدل ما الفيديو يتوقف بالكامل.
//
// محدودية معروفة: لو المانفست (.m3u8) مش منتهي بالامتداد ده في الـ path (نادر
// جدًا، أغلب الـ CDNs بتستخدم .m3u8 حرفيًا) ومفيش content-type واضح، هيتعامل
// معاه كملف خام بدل ما يتفحّص ويتعاد كتابته — وده ممكن يكسر الفيديوهات اللي
// فيها أكتر من جودة (الروابط الداخلية جواه هتفضل تشاور على Bunny مباشرة).

library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'api_client.dart';
import 'windows_security/loopback_tls.dart';
import 'windows_security/security_config.dart';
import 'windows_security/security_log.dart';
import 'windows_security/security_reporter.dart';
import 'windows_security/win32_bindings.dart';

class LocalVideoProxy {
  LocalVideoProxy._(this._server, this._token, this._httpClient,
      {required this.isSecure});

  /// true = الخادم المحلي شغّال بـ TLS (https://127.0.0.1:...). المستدعي لازم
  /// يضبط `tls-verify=no` في المشغّل قبل فتح الرابط لو القيمة دي true.
  final bool isSecure;

  final HttpServer _server;
  final String _token;
  final HttpClient _httpClient;

  final Map<int, Uri> _resources = <int, Uri>{};
  int _nextId = 1; // 0 محجوز للرابط الأساسي (الفيديو) دايمًا.

  static final Random _rng = Random.secure();

  /// بيبدأ خادم محلي جديد ويسجّل [primaryUpstreamUrl] كـ "رابط أساسي" (id=0).
  /// بيرجّع null لو أي حاجة فشلت (مش رابط http/https، أو الخادم فشل يفتح) —
  /// الاستخدام الصحيح: لو النتيجة null، استخدم [primaryUpstreamUrl] نفسه زي
  /// ما هو، من غير بروكسي.
  ///
  /// ماتستخدمهوش لروابط يوتيوب (googlevideo.com) — دي مش محتوى بتاعك، وجوجل
  /// بتربط رابطها بالـ IP بتاع الطالب وقت الطلب، فتمريرها عبر IP محلي غالبًا
  /// هيكسرها.
  static Future<LocalVideoProxy?> startFor(String primaryUpstreamUrl) async {
    HttpServer? server;
    try {
      final rootUri = Uri.parse(primaryUpstreamUrl);
      if (!rootUri.isScheme('http') && !rootUri.isScheme('https')) {
        return null;
      }

      var secure = false;
      await SecurityConfig.instance.ready;
      if (SecurityConfig.instance.enabled('proxy_tls')) {
        try {
          server = await HttpServer.bindSecure(
              InternetAddress.loopbackIPv4, 0, LoopbackTls.serverContext());
          secure = true;
        } catch (e) {
          SecurityLog.write('proxy', 'TLS bind failed ($e) -> falling back to plain HTTP');
        }
      }
      server ??= await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      SecurityLog.write('proxy',
          'started ${secure ? 'HTTPS (TLS)' : 'HTTP (plain)'} on 127.0.0.1:${server.port}');
      final tokenBytes = List<int>.generate(24, (_) => _rng.nextInt(256));
      final token = base64Url.encode(tokenBytes).replaceAll('=', '');
      final httpClient = ApiClient.createPinnedHttpClient();

      final proxy =
          LocalVideoProxy._(server, token, httpClient, isSecure: secure);
      proxy._resources[0] = rootUri;
      unawaited(proxy._serve());
      return proxy;
    } catch (_) {
      try {
        await server?.close(force: true);
      } catch (_) {}
      return null;
    }
  }

  /// الرابط المحلي بتاع الفيديو الأساسي — ادّيه للمشغّل بدل الرابط الحقيقي.
  String get primaryUrl => _localUrlFor(0);

  /// بيسجّل رابط إضافي (زي مسار صوتي خارجي منفصل) على نفس الخادم والجلسة،
  /// ويرجّع رابطه المحلي. null لو مش http/https (استخدم الرابط الأصلي
  /// وقتها — تدهور جزئي مقبول، مش فشل كامل).
  String? proxyUrlFor(String upstreamUrl) {
    try {
      final uri = Uri.parse(upstreamUrl);
      if (!uri.isScheme('http') && !uri.isScheme('https')) return null;
      final id = _nextId++;
      _resources[id] = uri;
      return _localUrlFor(id);
    } catch (_) {
      return null;
    }
  }

  String _localUrlFor(int id) =>
      '${isSecure ? 'https' : 'http'}://127.0.0.1:${_server.port}/$_token/$id';

  Future<void> _serve() async {
    await for (final request in _server) {
      unawaited(_handle(request));
    }
  }

  /// 🔒 [المرحلة 1 - بند 6] هل المتصل بالبروكسي هو عمليتنا؟ بنقارن PID صاحب
  /// اتصال الـ loopback (من جدول TCP في ويندوز) بالـ PID بتاعنا. أي برنامج تاني
  /// على الجهاز بيعرف المنفذ والـ token (مثلاً من الذاكرة أو من حزم الشبكة)
  /// مش هيقدر يسحب الفيديو من البروكسي.
  ///
  /// "مش معروف" (API فشل أو الصف مش لاقيينه) = مسموح (fail-open)، عشان عطل في
  /// الفحص ما يوقفش فيديو طالب سليم. المرفوض فعلاً بس لو PID مختلف بوضوح.
  bool _callerIsThisProcess(HttpRequest request) {
    try {
      final cfg = SecurityConfig.instance;
      // 🛡️ مقفول تمامًا من لوحة التحكم (لا رفض ولا مراقبة): ماننفّذش الفحص.
      if (!cfg.runs('proxy_pid')) return true;
      final info = request.connectionInfo;
      if (info == null) return true;
      final own = Win32Bindings.currentProcessId();
      if (own == 0) return true;
      final pid = Win32Bindings.loopbackConnectionOwnerPid(
        clientPort: info.remotePort,
        serverPort: info.localPort,
      );
      if (pid == null) {
        SecurityLog.write('proxy',
            'caller PID lookup failed (port ${info.remotePort}->${info.localPort}) -> ALLOW (fail-open)');
        SecurityReporter.report('proxy_caller_unknown',
            enforced: false, checkId: 'proxy_pid');
        return true;
      }
      if (pid == own) return true;
      final enforce = cfg.enforce('proxy_pid');
      SecurityLog.write('proxy',
          'FOREIGN caller pid=$pid own=$own enforced=$enforce -> '
          '${enforce ? '403 DENY' : 'allow (report only)'}');
      SecurityReporter.report('proxy_foreign_caller',
          detail: 'pid=$pid', enforced: enforce, checkId: 'proxy_pid');
      return !enforce;
    } catch (e) {
      SecurityLog.write('proxy', 'caller check threw: $e -> ALLOW');
      return true;
    }
  }

  Future<void> _handle(HttpRequest request) async {
    try {
      if (!_callerIsThisProcess(request)) {
        request.response.statusCode = HttpStatus.forbidden;
        await request.response.close();
        return;
      }

      final segments = request.uri.pathSegments;
      if (segments.length != 2 || segments[0] != _token) {
        SecurityLog.write('proxy', '403 bad token/path (segments=${segments.length})');
        request.response.statusCode = HttpStatus.forbidden;
        await request.response.close();
        return;
      }

      final id = int.tryParse(segments[1]);
      final upstream = id == null ? null : _resources[id];
      if (upstream == null) {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
        return;
      }

      final isHead = request.method == 'HEAD';
      final upstreamRequest = await _httpClient.getUrl(upstream);
      final range = request.headers.value(HttpHeaders.rangeHeader);
      if (range != null) {
        upstreamRequest.headers.set(HttpHeaders.rangeHeader, range);
      }
      final upstreamResponse = await upstreamRequest.close();

      // قائمة التشغيل (.m3u8) محتاجة إعادة كتابة؛ أي حاجة تانية (مقطع فيديو،
      // ملف صوت، مفتاح تشفير، init segment، أو فيديو عادي بدون HLS) بتتمرر
      // زي ما هي من غير ما نفتحها، عشان مانحمّلش ملفات كبيرة في الذاكرة.
      final isPlaylist = upstream.path.toLowerCase().endsWith('.m3u8') ||
          _isPlaylistContentType(upstreamResponse.headers.contentType);

      if (isPlaylist) {
        final text = await utf8.decoder.bind(upstreamResponse).join();
        final rewritten = _rewriteManifest(text, upstream);
        final bytes = utf8.encode(rewritten);
        request.response.statusCode = upstreamResponse.statusCode;
        request.response.headers.contentType =
            ContentType('application', 'vnd.apple.mpegurl', charset: 'utf-8');
        request.response.headers.contentLength = bytes.length;
        if (!isHead) request.response.add(bytes);
        await request.response.close();
        return;
      }

      request.response.statusCode = upstreamResponse.statusCode;
      final contentType = upstreamResponse.headers.contentType;
      if (contentType != null) request.response.headers.contentType = contentType;
      final acceptRanges = upstreamResponse.headers.value('accept-ranges');
      if (acceptRanges != null) {
        request.response.headers.set('accept-ranges', acceptRanges);
      }
      final contentRange = upstreamResponse.headers.value('content-range');
      if (contentRange != null) {
        request.response.headers.set('content-range', contentRange);
      }
      if (isHead) {
        final contentLength = upstreamResponse.headers.value('content-length');
        if (contentLength != null) {
          request.response.headers.set('content-length', contentLength);
        }
        // لازم نصرّف جسم رد السيرفر البعيد حتى لو مش محتاجينه (HEAD)، وإلا
        // ممكن الاتصال يفضل عالق في الـ connection pool بتاع الـ HttpClient.
        await upstreamResponse.drain<void>();
        await request.response.close();
        return;
      }
      await request.response.addStream(upstreamResponse);
      await request.response.close();
    } catch (_) {
      try {
        request.response.statusCode = HttpStatus.badGateway;
        await request.response.close();
      } catch (_) {}
    }
  }

  bool _isPlaylistContentType(ContentType? contentType) {
    if (contentType == null) return false;
    final full = '${contentType.primaryType}/${contentType.subType}'.toLowerCase();
    return full.contains('mpegurl');
  }

  /// بيعيد كتابة مانفست HLS: أي سطر مش تعليق (#) ولا فاضي هو رابط (مقطع أو
  /// playlist فرعي)، بنحوّله لرابط محلي. السطور اللي فيها `URI="..."` (زي
  /// #EXT-X-KEY و#EXT-X-MAP) بتتعامل بنفس الطريقة جوّه النص نفسه.
  /// [base] هو رابط المانفست الحالي نفسه (مش الرابط الأساسي للفيديو) — عشان
  /// الروابط النسبية جوّه playlist فرعي تتحل بالنسبة له هو، مش بالنسبة لأي
  /// حاجة تانية.
  String _rewriteManifest(String text, Uri base) {
    final uriAttr = RegExp(r'URI="([^"]*)"');
    final lines = text.split('\n');
    final out = <String>[];
    for (final line in lines) {
      if (line.startsWith('#EXT-X-KEY') || line.startsWith('#EXT-X-MAP')) {
        out.add(line.replaceAllMapped(uriAttr, (m) {
          final resolved = _resolveAndRegister(base, m.group(1)!);
          return 'URI="$resolved"';
        }));
      } else if (line.startsWith('#') || line.trim().isEmpty) {
        out.add(line);
      } else {
        out.add(_resolveAndRegister(base, line.trim()));
      }
    }
    return out.join('\n');
  }

  String _resolveAndRegister(Uri base, String reference) {
    try {
      final resolved = base.resolve(reference);
      final id = _nextId++;
      _resources[id] = resolved;
      return _localUrlFor(id);
    } catch (_) {
      // تعذّر تفسير الرابط (نادر) — رجّع المرجع الأصلي زي ما هو بدل ما نكسر
      // المانفست كله. غالبًا هيفشل لو اتطلب فعلًا، لكن ده أرحم من استثناء
      // يوقف تحويل باقي الملف.
      return reference;
    }
  }

  /// بيقفل الخادم المحلي والعميل المثبّت المرتبطين بيه. استدعيها لما الفيديو
  /// يتوقف أو الشاشة تتقفل.
  Future<void> stop() async {
    try {
      await _server.close(force: true);
    } catch (_) {}
    try {
      _httpClient.close(force: true);
    } catch (_) {}
    _resources.clear();
  }
}
