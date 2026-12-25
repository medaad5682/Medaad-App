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

// 🩺 [DIAG] نسخة بلوج تشخيصي مفصّل: كل اللي بيتكتب هنا بيروح لـ startup.log
// تحت التاج [sec:proxy]. مفيش أي رابط موقّع بيتكتب (بنكتب host + اسم الملف بس).
// السلوك الوظيفي زي الأصلي بالظبط، ما عدا إضافتين تشخيصيتين:
//   1) connectionTimeout = 20s على عميل الـ upstream (عشان أي تعليق يتحول لخطأ واضح).
//   2) badCertificateCallback بيسجّل الشهادة المرفوضة (subject/issuer) وبيرجّع false
//      (يعني لسه صارم ومبيقبلش أي شهادة).
class LocalVideoProxy {
  LocalVideoProxy._(this._server, this._token, this._httpClient, this._sid,
      {required this.isSecure});

  /// true = الخادم المحلي شغّال بـ TLS (https://127.0.0.1:...). المستدعي لازم
  /// يضبط `tls-verify=no` في المشغّل قبل فتح الرابط لو القيمة دي true.
  final bool isSecure;

  final HttpServer _server;
  final String _token;
  final HttpClient _httpClient;
  final int _sid; // رقم الجلسة (للتمييز بين أكتر من بروكسي في اللوج)

  final Map<int, Uri> _resources = <int, Uri>{};
  int _nextId = 1; // 0 محجوز للرابط الأساسي (الفيديو) دايمًا.

  static final Random _rng = Random.secure();
  static int _sessionCounter = 0;

  // ── 🩺 [DIAG] عدّادات وساعة ──
  final Stopwatch _life = Stopwatch()..start();
  int _reqSeq = 0;
  int _errCount = 0;
  int _bytesServed = 0;

  /// إجمالي البايتات اللي اتبعتت للمشغّل (لمعرفة هل التحميل لسه ماشي).
  int get bytesServed => _bytesServed;
  Timer? _noRequestWatchdog;
  Timer? _summaryTimer;
  static const int _maxDetailedLines = 80; // أسطر النجاح التفصيلية؛ الأخطاء دايمًا بتتسجل.

  static void _write(int sid, Stopwatch? life, String m) {
    final t = life == null ? '' : ' +${life.elapsedMilliseconds}ms';
    SecurityLog.write('proxy', '[#$sid$t] $m');
  }

  void _log(String m) => _write(_sid, _life, m);

  /// 🩺 بيشيل أي query / token من نص قبل ما يتكتب في اللوج. public عشان
  /// الشاشة تستخدمه لتنقية رسائل mpv كمان.
  static String scrub(String s) {
    var out = s;
    out = out.replaceAll(RegExp(r'bcdn_token=[^/&\s"]+'), 'bcdn_token=***');
    out = out.replaceAllMapped(
        RegExp(r'([?&](token|expires|signature|sig|key)=)[^&\s"]+',
            caseSensitive: false),
        (m) => '${m.group(1)}***');
    // 127.0.0.1:PORT/<رمز الجلسة>/ID  →  رمز الجلسة بيتخفى
    out = out.replaceAllMapped(
        RegExp(r'(127\.0\.0\.1:\d+)/[A-Za-z0-9_\-]{16,}/'),
        (m) => '${m.group(1)}/<tok>/');
    // أي query متبقية
    out = out.replaceAll(RegExp(r'\?[^\s"\x27,)]+'), '?…');
    return out;
  }

  /// host + اسم الملف الأخير بس (من غير query ولا token في الـ path).
  static String _short(Uri u) {
    final path = u.path.replaceAll(RegExp(r'bcdn_token=[^/&]+'), 'bcdn_token=***');
    final segs = path.split('/').where((s) => s.isNotEmpty).toList();
    var last = segs.isEmpty ? '' : segs.last;
    if (last.length > 60) last = '${last.substring(0, 60)}…';
    return '${u.scheme}://${u.host}${u.hasPort ? ':${u.port}' : ''}/…(${segs.length} seg)/$last${u.hasQuery ? ' (+query)' : ''}';
  }

  /// تصنيف الاستثناء بشكل يوضّح السبب مباشرة.
  static String _describe(Object e) {
    final String kind;
    if (e is HandshakeException) {
      kind = 'TLS-HANDSHAKE';
    } else if (e is CertificateException) {
      kind = 'TLS-CERT';
    } else if (e is TlsException) {
      kind = 'TLS';
    } else if (e is SocketException) {
      kind = 'SOCKET';
    } else if (e is TimeoutException) {
      kind = 'TIMEOUT';
    } else if (e is HttpException) {
      kind = 'HTTP';
    } else {
      kind = e.runtimeType.toString();
    }
    var msg = scrub(e.toString().replaceAll('\n', ' '));
    if (msg.length > 400) msg = '${msg.substring(0, 400)}…';
    return '$kind: $msg';
  }

  /// بيبدأ خادم محلي جديد ويسجّل [primaryUpstreamUrl] كـ "رابط أساسي" (id=0).
  /// بيرجّع null لو أي حاجة فشلت (مش رابط http/https، أو الخادم فشل يفتح) —
  /// الاستخدام الصحيح: لو النتيجة null، استخدم [primaryUpstreamUrl] نفسه زي
  /// ما هو، من غير بروكسي.
  ///
  /// ماتستخدمهوش لروابط يوتيوب (googlevideo.com).
  static Future<LocalVideoProxy?> startFor(String primaryUpstreamUrl) async {
    HttpServer? server;
    final sid = ++_sessionCounter;
    final startSw = Stopwatch()..start();
    try {
      final rootUri = Uri.parse(primaryUpstreamUrl);
      if (!rootUri.isScheme('http') && !rootUri.isScheme('https')) {
        _write(sid, startSw, 'startFor: not http/https -> no proxy (scheme=${rootUri.scheme})');
        return null;
      }
      _write(sid, startSw, 'startFor: upstream=${_short(rootUri)}');

      var secure = false;
      await SecurityConfig.instance.ready;
      final tlsFlag = SecurityConfig.instance.enabled('proxy_tls');
      _write(sid, startSw, 'config: proxy_tls enabled=$tlsFlag');
      if (tlsFlag) {
        try {
          server = await HttpServer.bindSecure(
              InternetAddress.loopbackIPv4, 0, LoopbackTls.serverContext());
          secure = true;
        } catch (e) {
          _write(sid, startSw,
              'TLS bind FAILED (${_describe(e)}) -> falling back to plain HTTP');
        }
      }
      server ??= await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      _write(sid, startSw,
          'started ${secure ? 'HTTPS (TLS)' : 'HTTP (plain)'} on 127.0.0.1:${server.port}');
      final tokenBytes = List<int>.generate(24, (_) => _rng.nextInt(256));
      final token = base64Url.encode(tokenBytes).replaceAll('=', '');

      // 🎬 الفيديو على Bunny (شهادته من SSL.com) → نضيف جذور SSL.com لعميل البروكسي بس.
      final httpClient =
          ApiClient.createPinnedHttpClient(extraRoots: videoCdnExtraRoots);
      httpClient.connectionTimeout = const Duration(seconds: 20);
      // 🩺 أهم سطر تشخيصي: لو شهادة الـ CDN مش متسلسلة على الجذور المثبّتة هيتسجل
      // هنا مين اللي أصدرها بالظبط. (لسه بيرفض — مفيش تخفيف للأمان.)
      httpClient.badCertificateCallback = (cert, host, port) {
        _write(sid, startSw,
            '⚠ UPSTREAM CERT REJECTED (pinned roots do not cover it) host=$host:$port '
            'subject="${cert.subject}" issuer="${cert.issuer}" '
            'valid=${cert.startValidity.toIso8601String()}..${cert.endValidity.toIso8601String()}');
        return false;
      };

      final proxy = LocalVideoProxy._(server, token, httpClient, sid,
          isSecure: secure);
      proxy._resources[0] = rootUri;

      // 🩺 لو مفيش ولا طلب وصل للبروكسي خلال 8 ثواني → غالبًا mpv فشل في
      // handshake مع شهادة الـ loopback (Dart بيبلع أخطاء الـ handshake بصمت).
      proxy._noRequestWatchdog = Timer(const Duration(seconds: 8), () {
        if (proxy._reqSeq == 0) {
          var info = '';
          try {
            final i = proxy._server.connectionsInfo();
            info = ' connectionsInfo(total=${i.total} active=${i.active} idle=${i.idle} closing=${i.closing})';
          } catch (_) {}
          proxy._log('⚠ NO REQUEST reached the proxy within 8s.$info '
              'Meaning: mpv never connected OR its TLS handshake with the loopback '
              'cert failed (check [sec:mpv] lines for "tls"/"Failed to open").');
        }
      });
      // 🩺 ملخص بعد 20 ثانية.
      proxy._summaryTimer = Timer(const Duration(seconds: 20), () {
        proxy._log('summary@20s: requests=${proxy._reqSeq} errors=${proxy._errCount} '
            'bytesServed=${proxy._bytesServed} resourcesRegistered=${proxy._resources.length}');
      });

      unawaited(proxy._serve());
      return proxy;
    } catch (e) {
      _write(sid, startSw, 'startFor FAILED: ${_describe(e)} -> returning null (direct URL)');
      try {
        await server?.close(force: true);
      } catch (_) {}
      return null;
    }
  }

  /// الرابط المحلي بتاع الفيديو الأساسي — ادّيه للمشغّل بدل الرابط الحقيقي.
  String get primaryUrl => _localUrlFor(0);

  /// بيسجّل رابط إضافي (زي مسار صوتي خارجي منفصل) على نفس الخادم والجلسة،
  /// ويرجّع رابطه المحلي. null لو مش http/https.
  String? proxyUrlFor(String upstreamUrl) {
    try {
      final uri = Uri.parse(upstreamUrl);
      if (!uri.isScheme('http') && !uri.isScheme('https')) return null;
      final id = _nextId++;
      _resources[id] = uri;
      _log('registered extra resource id=$id -> ${_short(uri)}');
      return _localUrlFor(id);
    } catch (_) {
      return null;
    }
  }

  String _localUrlFor(int id) =>
      '${isSecure ? 'https' : 'http'}://127.0.0.1:${_server.port}/$_token/$id';

  Future<void> _serve() async {
    try {
      await for (final request in _server) {
        unawaited(_handle(request));
      }
    } catch (e) {
      _log('server stream ERROR: ${_describe(e)}');
    }
    _log('server loop ended');
  }

  /// 🔒 هل المتصل بالبروكسي هو عمليتنا؟ (نفس المنطق الأصلي + لوج للأول 3 طلبات)
  bool _callerIsThisProcess(HttpRequest request, int seq) {
    try {
      final cfg = SecurityConfig.instance;
      if (!cfg.runs('proxy_pid')) return true;
      final info = request.connectionInfo;
      if (info == null) return true;
      final own = Win32Bindings.currentProcessId();
      if (own == 0) return true;
      final pid = Win32Bindings.loopbackConnectionOwnerPid(
        clientPort: info.remotePort,
        serverPort: info.localPort,
      );
      if (seq <= 3) {
        _log('caller check req#$seq: pid=$pid own=$own port ${info.remotePort}->${info.localPort}');
      }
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
    final seq = ++_reqSeq;
    _noRequestWatchdog?.cancel();
    final t0 = Stopwatch()..start();
    final detailed = seq <= _maxDetailedLines;
    var desc = 'req#$seq ${request.method}';
    try {
      if (seq == 1) {
        _log('FIRST request reached the proxy ✔ (mpv connected + TLS handshake OK) '
            'remote=${request.connectionInfo?.remotePort} path.segments=${request.uri.pathSegments.length}');
      }
      if (!_callerIsThisProcess(request, seq)) {
        _errCount++;
        _log('$desc -> 403 (foreign caller)');
        request.response.statusCode = HttpStatus.forbidden;
        await request.response.close();
        return;
      }

      final segments = request.uri.pathSegments;
      if (segments.length != 2 || segments[0] != _token) {
        _errCount++;
        _log('$desc -> 403 bad token/path (segments=${segments.length}, tokenMatch=${segments.isNotEmpty && segments[0] == _token})');
        request.response.statusCode = HttpStatus.forbidden;
        await request.response.close();
        return;
      }

      final id = int.tryParse(segments[1]);
      final upstream = id == null ? null : _resources[id];
      if (upstream == null) {
        _errCount++;
        _log('$desc -> 404 unknown resource id=${segments[1]} (registered=${_resources.length})');
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
        return;
      }

      final isHead = request.method == 'HEAD';
      final range = request.headers.value(HttpHeaders.rangeHeader);
      desc = 'req#$seq ${request.method} id=$id range=${range ?? '-'} -> ${_short(upstream)}';

      // 🩺 لو الـ upstream اتأخر أكتر من 10 ثواني من غير ما يرد بالـ headers.
      final slow = Timer(const Duration(seconds: 10),
          () => _log('$desc ⏳ SLOW: no upstream response headers after 10s (still waiting)'));
      final HttpClientResponse upstreamResponse;
      try {
        final upstreamRequest = await _httpClient.getUrl(upstream);
        if (range != null) {
          upstreamRequest.headers.set(HttpHeaders.rangeHeader, range);
        }
        upstreamResponse = await upstreamRequest.close();
      } finally {
        slow.cancel();
      }
      final status = upstreamResponse.statusCode;
      final hdrMs = t0.elapsedMilliseconds;
      final ct = upstreamResponse.headers.contentType;
      final cl = upstreamResponse.headers.value('content-length');
      final serverHdr = upstreamResponse.headers.value('server');
      final cdnReq = upstreamResponse.headers.value('cdn-requestid');

      // 🩺 أي رد فشل من الـ CDN: نسجّل أول 2KB من الـ body (غالبًا بيوضّح السبب).
      if (status >= 400) {
        _errCount++;
        final bb = await upstreamResponse.fold<BytesBuilder>(BytesBuilder(),
            (b, d) {
          if (b.length < 2048) b.add(d);
          return b;
        });
        final bodyBytes = bb.takeBytes();
        var snippet = scrub(utf8.decode(bodyBytes, allowMalformed: true)
            .replaceAll(RegExp(r'\s+'), ' '));
        if (snippet.length > 300) snippet = '${snippet.substring(0, 300)}…';
        _log('$desc ⚠ UPSTREAM HTTP $status in ${hdrMs}ms type=${ct?.mimeType} server=$serverHdr '
            'cdn-requestid=$cdnReq body="$snippet"');
        request.response.statusCode = status;
        if (ct != null) request.response.headers.contentType = ct;
        if (!isHead) request.response.add(bodyBytes);
        await request.response.close();
        return;
      }

      // قائمة التشغيل (.m3u8) محتاجة إعادة كتابة؛ أي حاجة تانية بتتمرر زي ما هي.
      final isPlaylist = upstream.path.toLowerCase().endsWith('.m3u8') ||
          _isPlaylistContentType(upstreamResponse.headers.contentType);

      if (isPlaylist) {
        final text = await utf8.decoder.bind(upstreamResponse).join();
        final before = _resources.length;
        final rewritten = _rewriteManifest(text, upstream);
        final bytes = utf8.encode(rewritten);
        final looksValid = text.trimLeft().startsWith('#EXTM3U');
        _log('$desc PLAYLIST status=$status in ${hdrMs}ms size=${text.length}B '
            'validM3U8=$looksValid entriesRegistered=${_resources.length - before}'
            '${looksValid ? '' : ' ⚠ first80="${scrub(text.length > 80 ? text.substring(0, 80) : text).replaceAll('\n', ' ')}"'}');
        request.response.statusCode = status;
        request.response.headers.contentType =
            ContentType('application', 'vnd.apple.mpegurl', charset: 'utf-8');
        request.response.headers.contentLength = bytes.length;
        if (!isHead) request.response.add(bytes);
        await request.response.close();
        _bytesServed += bytes.length;
        return;
      }

      request.response.statusCode = status;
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
        await upstreamResponse.drain<void>();
        await request.response.close();
        if (detailed) _log('$desc HEAD status=$status in ${hdrMs}ms len=$cl');
        return;
      }

      if (detailed) {
        _log('$desc upstream status=$status in ${hdrMs}ms type=${ct?.mimeType} len=$cl '
            'content-range=${contentRange ?? '-'} accept-ranges=${acceptRanges ?? '-'}');
      }
      var sent = 0;
      final counted = upstreamResponse.map((chunk) {
        sent += chunk.length;
        _bytesServed += chunk.length;
        return chunk;
      });
      try {
        await request.response.addStream(counted);
        await request.response.close();
        if (detailed || t0.elapsedMilliseconds > 5000) {
          _log('$desc DONE ${sent}B in ${t0.elapsedMilliseconds}ms');
        }
      } catch (e) {
        // غالبًا mpv قفل الاتصال (seek / تغيير جودة) — طبيعي. لو متكرر بدري = مشكلة.
        _log('$desc stream ABORTED after ${sent}B in ${t0.elapsedMilliseconds}ms: ${_describe(e)} '
            '(طبيعي لو المشغّل عمل seek/قفل الاتصال)');
      }
    } catch (e) {
      _errCount++;
      _log('$desc ✖ FAILED after ${t0.elapsedMilliseconds}ms: ${_describe(e)} -> 502');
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
  /// playlist فرعي)، بنحوّله لرابط محلي. [base] هو رابط المانفست الحالي نفسه.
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
    } catch (e) {
      _log('manifest: could not resolve a reference (${_describe(e)}) -> left as-is');
      return reference;
    }
  }

  /// بيقفل الخادم المحلي والعميل المثبّت المرتبطين بيه.
  Future<void> stop() async {
    _noRequestWatchdog?.cancel();
    _summaryTimer?.cancel();
    _log('stop(): requests=$_reqSeq errors=$_errCount bytesServed=$_bytesServed '
        'lifetime=${_life.elapsedMilliseconds}ms');
    try {
      await _server.close(force: true);
    } catch (_) {}
    try {
      _httpClient.close(force: true);
    } catch (_) {}
    _resources.clear();
  }
}
