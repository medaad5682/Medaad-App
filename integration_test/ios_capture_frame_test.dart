// اختبار تكامل (Integration) لـ captureFrame على iOS Simulator.
//   flutter test integration_test/ios_capture_frame_test.dart -d <simulator-id>
//
// الفكرة: فيديو 4 ثواني مولّد مسبقاً (متضمّن تحت كـ base64): ثانيتين أحمر
// ثم ثانيتين أخضر. بنشغّله بـ better_player_plus الحقيقي (الفورك)،
// ونروح لوقت معروف (seek) ونطلب captureFrame()، ونفحص لون البكسل اللي في
// النص: لازم أحمر في أول ثانيتين وأخضر بعدهم. لو رجع أسود/null/لون غلط
// يبقى الـ native مش بيسحب الإطار صح.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:better_player_plus/better_player_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'package:Medaad/core/utils/frame_sanity.dart';
import 'package:Medaad/core/utils/video_frame_composer.dart';
import 'package:Medaad/data/models/watermark_config.dart';
import 'package:Medaad/presentation/widgets/watermark/video_watermark_overlay.dart';

// فيديو Bunny الحقيقي (master playlist). التوكن بينتهي 2026-12-11 23:14 UTC —
// بعدها مرّر رابط جديد: flutter test ... --dart-define=HLS_URL=<الرابط>
const String _kHlsMasterUrl = String.fromEnvironment(
  'HLS_URL',
  defaultValue:
      'https://vz-7581f91f-69e.b-cdn.net/bcdn_token=r0aICN4nvlpzbcVC6NFC8c61R8exMI-aedO9eaEclrw&expires=1797030850&token_path=%2Fbe23c09a-1c1d-42f5-8534-4f72af62e80b%2F/be23c09a-1c1d-42f5-8534-4f72af62e80b/playlist.m3u8',
);
// نفس الـ header اللي الأب بيبعته للـ CDN (native_video_player_screen.dart).
const Map<String, String> _kHlsHeaders = {
  'User-Agent': 'ExoPlayerLib/2.18.1 (Linux; Android 12)',
};
const String _kWatermarkPhone = '01000000000';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final onIos = Platform.isIOS; // captureFrame() مخصوص iOS

  testWidgets(
    'captureFrame بيرجع بكسلات الفيديو الحقيقية (أحمر ثم أخضر) — شغّال/واقف/متكرر',
    (tester) async {
      final h = await _Harness.start(tester);
      try {
        // 1) واقف عند 0.5s → أحمر
        await h.controller.pause();
        await h.seekAndSettle(tester, 500);
        final f1 = await h.capture('paused@0.5s #1');
        _expectRed(f1, 'paused@0.5s #1');

        // أبعاد الإطار الأصلي 320x240 (نسبة 4:3)
        expect(f1.width / f1.height, closeTo(4 / 3, 0.02),
            reason: 'نسبة أبعاد الإطار غلط: ${f1.width}x${f1.height}');

        // 2) نفس اللحظة تاني وتالت (ده بيختبر مسار copyPixelBuffer==nil
        //    + إعادة المحاولة + الـ fallback)
        for (var i = 2; i <= 4; i++) {
          final f = await h.capture('paused@0.5s #$i');
          _expectRed(f, 'paused@0.5s #$i');
        }

        // 3) واقف عند 3.0s → أخضر
        await h.seekAndSettle(tester, 3000);
        final g1 = await h.capture('paused@3.0s #1');
        _expectGreen(g1, 'paused@3.0s #1');
        final g2 = await h.capture('paused@3.0s #2');
        _expectGreen(g2, 'paused@3.0s #2');

        // 4) وهو شغّال: نرجع للبداية ونشغّل ونلتقط بعد 0.4s → لسه أحمر
        await h.seekAndSettle(tester, 0);
        await h.controller.play();
        await tester.pump(const Duration(milliseconds: 400));
        final p1 = await h.capture('playing@~0.4s');
        _expectRed(p1, 'playing@~0.4s');
        await h.controller.pause();
      } finally {
        await h.dispose();
      }
    },
    skip: !onIos,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  testWidgets(
    'captureFrame شغّال بعد استبدال مصدر الفيديو (زي تغيير الجودة)',
    (tester) async {
      final h = await _Harness.start(tester);
      try {
        // نستبدل الـ AVPlayerItem بـ item جديد → لازم الـ output يتركّب عليه
        h.initialized = Completer<void>();
        await h.controller.setupDataSource(
          BetterPlayerDataSource(BetterPlayerDataSourceType.file, h.file.path),
        );
        await _waitFor(
            tester, () => h.initialized.isCompleted, 'initialized بعد استبدال المصدر');

        await h.controller.pause();
        await h.seekAndSettle(tester, 3000);
        final g = await h.capture('after-replace paused@3.0s');
        _expectGreen(g, 'after-replace paused@3.0s');
      } finally {
        await h.dispose();
      }
    },
    skip: !onIos,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  // ③ الدمج الكامل على فيديو Bunny حقيقي (HLS، ساعة و6 دقايق) + العلامة المائية
  //    الحقيقية (VideoWatermarkOverlay برقم 01000000000):
  //    لكل جودة × 3 أماكن (4s شغّال / نص الفيديو / قبل الآخر بـ 20s) × رأسي وأفقي.
  //    الصندوق = شاشة الموبايل كلها زي الأب. الاتجاه بيتحدد من MediaQuery
  //    (العلامة بتنحصر جوه الفيديو في الرأسي بس)، والإطار الـ native نفسه
  //    ما بيعتمدش على الاتجاه، فبنسحبه مرة وندمجه على الاتجاهين.
  testWidgets(
    'الدمج الكامل: فيديو HLS حقيقي + العلامة المائية الحقيقية (كل الجودات × رأسي/أفقي)',
    (tester) async {
      final qualities = await _fetchHlsQualities(_kHlsMasterUrl);
      debugPrint('HLS_QUALITIES: ${qualities.map((q) => q.describe()).join(' | ')}');
      expect(qualities, isNotEmpty, reason: 'الـ master playlist مفيهوش جودات');

      final boxKey = GlobalKey();
      final wmKey = GlobalKey();
      final ar = ValueNotifier<double?>(null);
      final boxSize = ValueNotifier<Size>(_kPortraitBox);
      final h = await _Harness.start(
        tester,
        dataSource: _hlsSource(qualities.first.url),
        initTimeout: const Duration(seconds: 60),
        wrap: (player) => ValueListenableBuilder<Size>(
          valueListenable: boxSize,
          // FittedBox: الصندوق الأفقي (640) أعرض من شاشة الـ Simulator الرأسية،
          // فبنصغّر العرض بس — الـ RepaintBoundary بيتصوّر بمقاسه الحقيقي.
          builder: (context, size, _) => FittedBox(
            child: RepaintBoundary(
              key: boxKey,
              child: SizedBox.fromSize(
                size: size,
                child: MediaQuery(
                  data: MediaQuery.of(context).copyWith(size: size),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      player,
                      RepaintBoundary(
                        key: wmKey,
                        child: ValueListenableBuilder<double?>(
                          valueListenable: ar,
                          builder: (_, v, __) => VideoWatermarkOverlay(
                            config: const WatermarkVideoConfig(motion: 'static'),
                            text: _kWatermarkPhone,
                            videoAspectRatio: v,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      try {
        for (var i = 0; i < qualities.length; i++) {
          final q = qualities[i];
          if (i > 0) {
            h.initialized = Completer<void>();
            await h.controller.setupDataSource(_hlsSource(q.url));
            await _waitFor(tester, () => h.initialized.isCompleted,
                'initialized [${q.label}]',
                timeout: const Duration(seconds: 60));
          }
          await _checkHlsQuality(tester, h, q, boxKey, wmKey, ar, boxSize);
        }
      } finally {
        await h.dispose();
        ar.dispose();
        boxSize.dispose();
      }
    },
    skip: !onIos,
    timeout: const Timeout(Duration(minutes: 25)),
  );
}

// ───────────────────────── helpers ─────────────────────────

class _Harness {
  _Harness(this.controller, this.file);
  final BetterPlayerController controller;
  final File file;
  Completer<void> initialized = Completer<void>();

  static Future<_Harness> start(
    WidgetTester tester, {
    Widget Function(Widget player)? wrap,
    BetterPlayerDataSource? dataSource,
    Duration initTimeout = const Duration(seconds: 25),
  }) async {
    final dir = await Directory.systemTemp.createTemp('capture_test');
    final file = File('${dir.path}/color_test.mp4');
    await file.writeAsBytes(base64Decode(_videoBase64.replaceAll(RegExp(r'\s'), '')));

    final controller = BetterPlayerController(
      BetterPlayerConfiguration(
        autoPlay: false,
        looping: false,
        handleLifecycle: false,
        autoDispose: false,
        controlsConfiguration: BetterPlayerControlsConfiguration(showControls: false),
      ),
      betterPlayerDataSource: dataSource ??
          BetterPlayerDataSource(BetterPlayerDataSourceType.file, file.path),
    );

    final h = _Harness(controller, file);
    controller.addEventsListener((e) {
      if (e.betterPlayerEventType == BetterPlayerEventType.initialized &&
          !h.initialized.isCompleted) {
        h.initialized.complete();
      }
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          backgroundColor: Colors.black,
          body: Center(
            child: wrap != null
                ? wrap(BetterPlayer(controller: controller))
                : AspectRatio(
                    aspectRatio: 4 / 3,
                    child: BetterPlayer(controller: controller),
                  ),
          ),
        ),
      ),
    );
    await _waitFor(tester, () => h.initialized.isCompleted,
        'حدث initialized من المشغّل (الفيديو ما اشتغلش؟)',
        timeout: initTimeout);
    return h;
  }

  Future<void> seekAndSettle(WidgetTester tester, int ms) async {
    await controller.seekTo(Duration(milliseconds: ms));
    await tester.pump(const Duration(milliseconds: 700));
  }

  Future<_Frame> capture(String label) async =>
      _Frame.decode(await captureBytes(label));

  Future<Uint8List> captureBytes(String label, {bool log = true}) async {
    final vpc = controller.videoPlayerController;
    expect(vpc, isNotNull, reason: '[$label] videoPlayerController is null');
    // لو الـ native رجّع خطأ (NO_FRAME/NO_OUTPUT/...) هيطلع PlatformException
    // برسالة فيها السبب ويفشّل الاختبار بيها.
    final png = await vpc!.captureFrame();
    expect(png, isNotNull, reason: '[$label] captureFrame() رجّع null');
    expect(png!.isNotEmpty, isTrue, reason: '[$label] captureFrame() رجّع bytes فاضية');
    // للتشخيص: الـ PNG صغير (لون واحد) فبنطبعه base64 عشان تقدر تشوفه لو فشل.
    if (log) debugPrint('FRAME_PNG_BASE64[$label]: ${base64Encode(png)}');
    return png;
  }

  Future<void> dispose() async {
    try {
      controller.dispose(forceDispose: true);
    } catch (_) {}
    try {
      await file.parent.delete(recursive: true);
    } catch (_) {}
  }
}

Future<void> _waitFor(
  WidgetTester tester,
  bool Function() cond,
  String what, {
  Duration timeout = const Duration(seconds: 25),
}) async {
  final end = DateTime.now().add(timeout);
  while (!cond()) {
    if (DateTime.now().isAfter(end)) {
      fail('Timeout (${timeout.inSeconds}s) في انتظار: $what');
    }
    await tester.pump(const Duration(milliseconds: 100));
  }
}

// ───────────────────────── HLS helpers ─────────────────────────

class _HlsQuality {
  _HlsQuality(this.label, this.url, this.width, this.height, this.bandwidth);
  final String label;
  final String url;
  final int? width, height, bandwidth;

  // من غير الرابط نفسه (فيه التوكن) عشان ما يتسربش في اللوج.
  String describe() => '$label ${width ?? '?'}x${height ?? '?'}'
      ' ${bandwidth == null ? '' : '${(bandwidth! / 1000).round()}kbps'}';
}

/// بيقرا الـ master playlist ويرجّع كل جودة برابطها الكامل (مرتّبة من الأقل للأعلى).
Future<List<_HlsQuality>> _fetchHlsQualities(String masterUrl) async {
  final master = Uri.parse(masterUrl);
  final client = HttpClient();
  try {
    final req = await client.getUrl(master);
    _kHlsHeaders.forEach(req.headers.set);
    final resp = await req.close();
    final body = await resp.transform(utf8.decoder).join();
    if (resp.statusCode != 200) {
      fail('الـ master playlist رجّع HTTP ${resp.statusCode} '
          '(التوكن انتهى أو الرابط غلط؟)');
    }
    final lines = const LineSplitter().convert(body);
    final out = <_HlsQuality>[];
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i].trim();
      if (!line.startsWith('#EXT-X-STREAM-INF:')) continue;
      var j = i + 1;
      while (j < lines.length &&
          (lines[j].trim().isEmpty || lines[j].trim().startsWith('#'))) {
        j++;
      }
      if (j >= lines.length) break;
      final res = RegExp(r'RESOLUTION=(\d+)x(\d+)').firstMatch(line);
      final bw = RegExp(r'(?:^|[:,])BANDWIDTH=(\d+)').firstMatch(line);
      final w = res == null ? null : int.parse(res.group(1)!);
      final hgt = res == null ? null : int.parse(res.group(2)!);
      out.add(_HlsQuality(
        hgt != null ? '${hgt}p' : 'v${out.length + 1}',
        master.resolve(lines[j].trim()).toString(),
        w,
        hgt,
        bw == null ? null : int.parse(bw.group(1)!),
      ));
      i = j;
    }
    if (out.isEmpty) {
      fail('مفيش #EXT-X-STREAM-INF في الـ playlist:\n'
          '${body.length > 400 ? body.substring(0, 400) : body}');
    }
    out.sort((a, b) => (a.height ?? 0).compareTo(b.height ?? 0));
    return out;
  } finally {
    client.close(force: true);
  }
}

BetterPlayerDataSource _hlsSource(String url) => BetterPlayerDataSource(
      BetterPlayerDataSourceType.network,
      url,
      headers: _kHlsHeaders,
      videoFormat: BetterPlayerVideoFormat.hls,
      cacheConfiguration: const BetterPlayerCacheConfiguration(useCache: false),
      notificationConfiguration: const BetterPlayerNotificationConfiguration(
        showNotification: false,
      ),
    );

// الشاشة كلها (logical) في كل اتجاه — الصندوق اللي بيتصوّر زي الأب.
const Size _kPortraitBox = Size(360, 640);
const Size _kLandscapeBox = Size(640, 360);

String _fmt(Duration d) =>
    '${d.inHours}:${(d.inMinutes % 60).toString().padLeft(2, '0')}:'
    '${(d.inSeconds % 60).toString().padLeft(2, '0')}';

/// زي [_waitFor] بس من غير ما يفشّل الاختبار (بيرجّع false لو الوقت خلص).
Future<bool> _waitSoft(WidgetTester tester, bool Function() cond,
    {Duration timeout = const Duration(seconds: 15)}) async {
  final end = DateTime.now().add(timeout);
  while (!cond()) {
    if (DateTime.now().isAfter(end)) return false;
    await tester.pump(const Duration(milliseconds: 100));
  }
  return true;
}

/// جودة واحدة: المدة ← (4s شغّال، نص الفيديو، قبل الآخر بـ 20s) ← سحب ودمج رأسي/أفقي.
Future<void> _checkHlsQuality(
  WidgetTester tester,
  _Harness h,
  _HlsQuality q,
  GlobalKey boxKey,
  GlobalKey wmKey,
  ValueNotifier<double?> ar,
  ValueNotifier<Size> boxSize,
) async {
  Duration pos() =>
      h.controller.videoPlayerController?.value.position ?? Duration.zero;

  final dur =
      h.controller.videoPlayerController?.value.duration ?? Duration.zero;
  debugPrint('HLS_DURATION[${q.label}]: ${_fmt(dur)}');
  expect(
    dur >= const Duration(minutes: 65) && dur <= const Duration(minutes: 67),
    isTrue,
    reason: '[${q.label}] مدة الفيديو ${_fmt(dur)} مش ساعة و6 دقايق '
        '(الـ playlist ناقص؟)',
  );

  // أ) تشغيل عادي من الأول لحد 4s ثم إيقاف
  await h.controller.play();
  await _waitFor(tester, () => pos() >= const Duration(seconds: 4),
      'التشغيل لحد 4s [${q.label}]',
      timeout: const Duration(seconds: 60));
  await h.controller.pause();
  await tester.pump(const Duration(milliseconds: 800));
  await _composeBothOrientations(
      tester, h, q, 'play@${_fmt(pos())}', boxKey, wmKey, ar, boxSize);

  // ب) و ج) seek وهو واقف لنص الفيديو وقبل الآخر بـ 20 ثانية
  final targets = <String, Duration>{
    'mid': dur ~/ 2,
    'end': dur - const Duration(seconds: 20),
  };
  for (final t in targets.entries) {
    await h.controller.seekTo(t.value);
    await _waitFor(
      tester,
      () => (pos() - t.value).abs() <= const Duration(seconds: 3),
      'seek لـ ${_fmt(t.value)} [${q.label}]',
      timeout: const Duration(seconds: 60),
    );
    // نستنى الـ buffering يخلص (من غير ما نفشّل لو الحدث ما وصلش)
    await _waitSoft(tester,
        () => !(h.controller.videoPlayerController?.value.isBuffering ?? false));
    await tester.pump(const Duration(milliseconds: 1000));
    await _composeBothOrientations(tester, h, q, '${t.key}@${_fmt(t.value)}',
        boxKey, wmKey, ar, boxSize);
  }
}

/// سحب إطار واحد من الـ native ودمجه مع العلامة الحقيقية في الرأسي والأفقي.
Future<void> _composeBothOrientations(
  WidgetTester tester,
  _Harness h,
  _HlsQuality q,
  String at,
  GlobalKey boxKey,
  GlobalKey wmKey,
  ValueNotifier<double?> ar,
  ValueNotifier<Size> boxSize,
) async {
  final tag = 'hls ${q.label} $at';

  // ① الإطار الخام (مش بنطبعه: الجودات العالية كبيرة على اللوج)
  final raw = await h.captureBytes(tag, log: false);
  final rf = await _Frame.decode(raw);
  final luma = await FrameSanity.meanLuma(raw);
  debugPrint('HLS_FRAME[$tag]: ${rf.width}x${rf.height} '
      '(playlist ${q.width ?? '?'}x${q.height ?? '?'}) luma=${luma.toStringAsFixed(1)}');
  expect(luma >= FrameSanity.blackThreshold, isTrue,
      reason: '[$tag] الإطار الخام أسود (luma=$luma)');
  if (q.width != null && q.height != null) {
    expect(
      (rf.width - q.width!).abs() <= 2 && (rf.height - q.height!).abs() <= 2,
      isTrue,
      reason: '[$tag] أبعاد الإطار ${rf.width}x${rf.height} '
          'مش مطابقة للجودة ${q.width}x${q.height}',
    );
  }
  ar.value = rf.width / rf.height;

  const pr = 1.5;
  for (final portrait in const [true, false]) {
    final orient = portrait ? 'portrait' : 'landscape';
    final otag = '$tag $orient';
    boxSize.value = portrait ? _kPortraitBox : _kLandscapeBox;
    await tester.pump(const Duration(milliseconds: 300));

    final box =
        boxKey.currentContext!.findRenderObject() as RenderRepaintBoundary;
    final wm = wmKey.currentContext!.findRenderObject() as RenderRepaintBoundary;
    expect(box.size, boxSize.value, reason: '[$otag] مقاس الصندوق');

    final overlay = await wm.toImage(pixelRatio: pr);
    final Uint8List withWm;
    final Uint8List noWm;
    try {
      // ② الدمج (بالعلامة ومن غيرها عشان نعرف مكان العلامة بالفرق بينهم)
      withWm = await VideoFrameComposer.compose(
        frameBytes: raw,
        boxSize: box.size,
        pixelRatio: pr,
        fit: BoxFit.contain,
        overlay: overlay,
      );
      noWm = await VideoFrameComposer.compose(
        frameBytes: raw,
        boxSize: box.size,
        pixelRatio: pr,
        fit: BoxFit.contain,
      );
    } finally {
      overlay.dispose();
    }
    debugPrint('COMPOSED_PNG_BASE64[$otag]: ${base64Encode(withWm)}');

    final c = await _Frame.decode(withWm);
    expect(c.width, (box.size.width * pr).round(), reason: '[$otag] عرض الناتج');
    expect(c.height, (box.size.height * pr).round(), reason: '[$otag] ارتفاع الناتج');

    // مستطيل الفيديو جوه الصندوق (contain). في الرأسي العلامة محصورة جواه،
    // في الأفقي العلامة على الشاشة كلها (نفس سلوك VideoWatermarkOverlay).
    final fitted = applyBoxFit(BoxFit.contain,
        Size(rf.width.toDouble(), rf.height.toDouble()), box.size);
    final video =
        Alignment.center.inscribe(fitted.destination, Offset.zero & box.size);
    final area = portrait ? video : Offset.zero & box.size;

    final d = c.diffRect(await _Frame.decode(noWm));
    expect(d, isNotNull, reason: '[$otag] العلامة المائية مش ظاهرة في الصورة المدموجة');
    final mark =
        Rect.fromLTRB(d!.left / pr, d.top / pr, d.right / pr, d.bottom / pr);
    debugPrint('WATERMARK_RECT[$otag]: $mark  area: $area  video: $video');

    // top_right: في النص اليمين وفي النص اللي فوق من المساحة، ومش برّاها.
    expect(mark.left >= area.center.dx, isTrue,
        reason: '[$otag] العلامة المفروض يمين: $mark / $area');
    expect(mark.right <= area.right + 1, isTrue,
        reason: '[$otag] العلامة طالعة برّه يمين: $mark / $area');
    expect(mark.top >= area.top - 1, isTrue,
        reason: '[$otag] العلامة طالعة فوق المساحة (على الشريط الأسود؟): $mark / $area');
    expect(mark.bottom <= area.center.dy, isTrue,
        reason: '[$otag] العلامة المفروض في النص اللي فوق: $mark / $area');
  }
}

class _Px {
  const _Px(this.r, this.g, this.b);
  final int r, g, b;
  bool get isRed => r > 150 && g < 100 && b < 100;
  bool get isBlue => b > 150 && r < 100 && g < 100;
  bool get isBlack => r < 40 && g < 40 && b < 40;
  bool get isGreen => g > 150 && r < 100 && b < 100;
  @override
  String toString() => 'RGB($r,$g,$b)';
}

class _Frame {
  _Frame(this.width, this.height, this._data);
  final int width, height;
  final ByteData _data;

  static Future<_Frame> decode(Uint8List png) async {
    final codec = await ui.instantiateImageCodec(png);
    final img = (await codec.getNextFrame()).image;
    final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
    return _Frame(img.width, img.height, bd!);
  }

  _Px at(int x, int y) {
    final i = (y * width + x) * 4;
    return _Px(_data.getUint8(i), _data.getUint8(i + 1), _data.getUint8(i + 2));
  }

  /// المستطيل (بالبكسل) اللي فيه كل البكسلات المختلفة عن [o]، أو null لو متطابقين.
  Rect? diffRect(_Frame o, {int tol = 8}) {
    var minX = width, minY = height, maxX = -1, maxY = -1;
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final i = (y * width + x) * 4;
        if ((_data.getUint8(i) - o._data.getUint8(i)).abs() > tol ||
            (_data.getUint8(i + 1) - o._data.getUint8(i + 1)).abs() > tol ||
            (_data.getUint8(i + 2) - o._data.getUint8(i + 2)).abs() > tol) {
          if (x < minX) minX = x;
          if (x > maxX) maxX = x;
          if (y < minY) minY = y;
          if (y > maxY) maxY = y;
        }
      }
    }
    if (maxX < 0) return null;
    return Rect.fromLTRB(
        minX.toDouble(), minY.toDouble(), maxX + 1.0, maxY + 1.0);
  }

  _Px get center {
    final i = ((height ~/ 2) * width + (width ~/ 2)) * 4;
    return _Px(_data.getUint8(i), _data.getUint8(i + 1), _data.getUint8(i + 2));
  }
}

void _expectRed(_Frame f, String label) => expect(f.center.isRed, isTrue,
    reason: '[$label] المفروض أحمر لكن البكسل اللي في النص = ${f.center} (أسود = الإطار فاضي)');

void _expectGreen(_Frame f, String label) => expect(f.center.isGreen, isTrue,
    reason: '[$label] المفروض أخضر لكن البكسل اللي في النص = ${f.center} (أسود = الإطار فاضي)');

// فيديو mp4 صغير (~3.4KB): 320x240، ثانيتين أحمر ثم ثانيتين أخضر، H.264.
const String _videoBase64 =
    'AAAAIGZ0eXBpc29tAAACAGlzb21pc28yYXZjMW1wNDEAAAQ2bW9vdgAAAGxtdmhkAAAAAAAAAAAAAAAAAAAD6AAAD6AAAQAAAQAA'
    'AAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAgAA'
    'A2B0cmFrAAAAXHRraGQAAAADAAAAAAAAAAAAAAABAAAAAAAAD6AAAAAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAA'
    'AAAAAAAAAAAAAABAAAAAAUAAAADwAAAAAAAkZWR0cwAAABxlbHN0AAAAAAAAAAEAAA+gAAAAAAABAAAAAALYbWRpYQAAACBtZGhk'
    'AAAAAAAAAAAAAAAAAAA8AAAA8ABVxAAAAAAALWhkbHIAAAAAAAAAAHZpZGUAAAAAAAAAAAAAAABWaWRlb0hhbmRsZXIAAAACg21p'
    'bmYAAAAUdm1oZAAAAAEAAAAAAAAAAAAAACRkaW5mAAAAHGRyZWYAAAAAAAAAAQAAAAx1cmwgAAAAAQAAAkNzdGJsAAAAz3N0c2QA'
    'AAAAAAAAAQAAAL9hdmMxAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAUAA8ABIAAAASAAAAAAAAAABFUxhdmM2MC4zMS4xMDIgbGli'
    'eDI2NAAAAAAAAAAAAAAAGP//AAAAMmF2Y0MBQsAe/+EAG2dCwB7aBQfsBagICAoAAAMAAgAAAwA8HixdQAEABGjOPIAAAAATY29s'
    'cm5jbHgAAQABAAEAAAAAEHBhc3AAAAABAAAAAQAAABRidHJ0AAAAAAAAEcgAABHIAAAAGHN0dHMAAAAAAAAAAQAAADwAAAQAAAAA'
    'IHN0c3MAAAAAAAAABAAAAAEAAAAQAAAAHwAAAC4AAAAcc3RzYwAAAAAAAAABAAAAAQAAADwAAAABAAABBHN0c3oAAAAAAAAAAAAA'
    'ADwAAAN8AAAACwAAAAsAAAALAAAACwAAAAsAAAALAAAACwAAAAsAAAALAAAACwAAAAsAAAALAAAACwAAAAsAAAEAAAAACwAAAAsA'
    'AAALAAAACwAAAAsAAAALAAAACwAAAAsAAAALAAAACwAAAAsAAAALAAAACwAAAAsAAAEAAAAACwAAAAsAAAALAAAACwAAAAsAAAAL'
    'AAAACwAAAAsAAAALAAAACwAAAAsAAAALAAAACwAAAAsAAAEAAAAACwAAAAsAAAALAAAACwAAAAsAAAALAAAACwAAAAsAAAALAAAA'
    'CwAAAAsAAAALAAAACwAAAAsAAAAUc3RjbwAAAAAAAAABAAAEZgAAAGJ1ZHRhAAAAWm1ldGEAAAAAAAAAIWhkbHIAAAAAAAAAAG1k'
    'aXJhcHBsAAAAAAAAAAAAAAAALWlsc3QAAAAlqXRvbwAAAB1kYXRhAAAAAQAAAABMYXZmNjAuMTYuMTAwAAAACGZyZWUAAAjsbWRh'
    'dAAAAngGBf//dNxF6b3m2Ui3lizYINkj7u94MjY0IC0gY29yZSAxNjQgcjMxMDggMzFlMTlmOSAtIEguMjY0L01QRUctNCBBVkMg'
    'Y29kZWMgLSBDb3B5bGVmdCAyMDAzLTIwMjMgLSBodHRwOi8vd3d3LnZpZGVvbGFuLm9yZy94MjY0Lmh0bWwgLSBvcHRpb25zOiBj'
    'YWJhYz0wIHJlZj0xIGRlYmxvY2s9MTowOjAgYW5hbHlzZT0weDE6MHgxIG1lPWhleCBzdWJtZT0yIHBzeT0xIHBzeV9yZD0xLjAw'
    'OjAuMDAgbWl4ZWRfcmVmPTAgbWVfcmFuZ2U9MTYgY2hyb21hX21lPTEgdHJlbGxpcz0wIDh4OGRjdD0wIGNxbT0wIGRlYWR6b25l'
    'PTIxLDExIGZhc3RfcHNraXA9MSBjaHJvbWFfcXBfb2Zmc2V0PTAgdGhyZWFkcz0xIGxvb2thaGVhZF90aHJlYWRzPTEgc2xpY2Vk'
    'X3RocmVhZHM9MCBucj0wIGRlY2ltYXRlPTEgaW50ZXJsYWNlZD0wIGJsdXJheV9jb21wYXQ9MCBzdGl0Y2hhYmxlPTEgY29uc3Ry'
    'YWluZWRfaW50cmE9MCBiZnJhbWVzPTAgd2VpZ2h0cD0wIGtleWludD0xNSBrZXlpbnRfbWluPTggc2NlbmVjdXQ9MCBpbnRyYV9y'
    'ZWZyZXNoPTAgcmNfbG9va2FoZWFkPTEwIHJjPWNyZiBtYnRyZWU9MSBjcmY9MjMuMCBxY29tcD0wLjYwIHFwbWluPTAgcXBtYXg9'
    'NjkgcXBzdGVwPTQgaXBfcmF0aW89MS40MCBhcT0xOjEuMDAAgAAAAPxliIQEf///BFFAAEQ3xwABDJjgACelJycnJycnJycnJycn'
    'JycnJycnJ1111111111111111111111111111111111111111111111111111111111111111111111111111111111111111111'
    '1111111111111111111111111111111111111111111111111111111111111111111111111111111111111111111111111111'
    '111111111111111111111111111111111111111111111111111111111111111111111111111111111111111114AAAAAHQZog'
    'EfAJbAAAAAdBmkAR8AlsAAAAB0GaYBHwCWwAAAAHQZqAEfAJbAAAAAdBmqAR8AlsAAAAB0GawBHwCWwAAAAHQZrgEfAJbAAAAAdB'
    'mwAR8AlsAAAAB0GbIBHwCWwAAAAHQZtAEfAJbAAAAAdBm2AR8AlsAAAAB0GbgBHwCWwAAAAHQZugEfAJbAAAAAdBm8AR8AlsAAAA'
    '/GWIggE////BFFAAEV/xwABEJjgACnJJycnJycnJycnJycnJycnJycnJ11111111111111111111111111111111111111111111'
    '1111111111111111111111111111111111111111111111111111111111111111111111111111111111111111111111111111'
    '1111111111111111111111111111111111111111111111111111111111111111111111111111111111111111111111111111'
    '1111111111111111111111111111111111114AAAAAdBmiAR8AlsAAAAB0GaQBHwCWwAAAAHQZpgEfAJbAAAAAdBmoAR8AlsAAAA'
    'B0GaoBHwCWwAAAAHQZrAEfAJbAAAAAdBmuAR8AlsAAAAB0GbABHwCWwAAAAHQZsgEfAJbAAAAAdBm0AR8AlsAAAAB0GbYBHwCWwA'
    'AAAHQZuAEfAJbAAAAAdBm6AR8AlsAAAAB0GbwBDwCWwAAAD8ZYiEBT///wRRQABD48cAAUJ44AAp5ycnJycnJycnJycnJycnJycn'
    'Jydddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd'
    'dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd'
    'ddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddeAAAAAB0GaIBHwCWwA'
    'AAAHQZpAEfAJbAAAAAdBmmAR8AlsAAAAB0GagBHwCWwAAAAHQZqgEfAJbAAAAAdBmsAR8AlsAAAAB0Ga4BHwCWwAAAAHQZsAEfAJ'
    'bAAAAAdBmyAR8AlsAAAAB0GbQBHwCWwAAAAHQZtgEfAJbAAAAAdBm4AR8AlsAAAAB0GboBHwCWwAAAAHQZvAEfAJbAAAAPxliIIB'
    'T///wRRQABD48cAAUJ44AAp5ycnJycnJycnJycnJycnJycnJyddddddddddddddddddddddddddddddddddddddddddddddddddd'
    'dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd'
    'dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd'
    'dddddddddddddddddddddddddddddeAAAAAHQZogEfAJbAAAAAdBmkAR8AlsAAAAB0GaYBHwCWwAAAAHQZqAEfAJbAAAAAdBmqAR'
    '8AlsAAAAB0GawBHwCWwAAAAHQZrgEfAJbAAAAAdBmwAR8AlsAAAAB0GbIBHwCWwAAAAHQZtAEfAJbAAAAAdBm2AQ8AlsAAAAB0Gb'
    'gBDwCWwAAAAHQZugEPAJbAAAAAdBm8A7wCWw';
