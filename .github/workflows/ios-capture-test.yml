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

import 'package:Medaad/core/utils/video_frame_composer.dart';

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

  // ③ الدمج الكامل زي _captureIosFramePng في الأب بالظبط:
  //    captureFrame (native) + العلامة المائية من RepaintBoundary → VideoFrameComposer.
  //    الصندوق 300x150 (2:1) والفيديو 4:3 → contain: فيديو عرضه 200 من x=50 لـ 250
  //    وشريطين أسودين على الجنبين. العلامة = مربع أزرق 20x20 في الركن الأيسر العلوي.
  testWidgets(
    'الدمج الكامل: إطار الـ native + العلامة المائية → VideoFrameComposer',
    (tester) async {
      final boxKey = GlobalKey();
      final wmKey = GlobalKey();
      final h = await _Harness.start(
        tester,
        wrap: (player) => RepaintBoundary(
          key: boxKey,
          child: SizedBox(
            width: 300,
            height: 150,
            child: Stack(
              fit: StackFit.expand,
              children: [
                player,
                RepaintBoundary(
                  key: wmKey,
                  child: const Stack(
                    children: [
                      Positioned(
                        left: 0,
                        top: 0,
                        width: 20,
                        height: 20,
                        child: ColoredBox(color: Color(0xFF0000FF)),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      try {
        await h.controller.pause();
        await h.seekAndSettle(tester, 500);
        final raw = await h.captureBytes('compose-src paused@0.5s');

        final box =
            boxKey.currentContext!.findRenderObject() as RenderRepaintBoundary;
        final wm =
            wmKey.currentContext!.findRenderObject() as RenderRepaintBoundary;
        final dpr = tester.view.devicePixelRatio;
        final overlay = await wm.toImage(pixelRatio: dpr);
        final Uint8List composed;
        try {
          composed = await VideoFrameComposer.compose(
            frameBytes: raw,
            boxSize: box.size,
            pixelRatio: dpr,
            fit: BoxFit.contain,
            overlay: overlay,
          );
        } finally {
          overlay.dispose();
        }
        debugPrint('COMPOSED_PNG_BASE64[compose paused@0.5s]: ${base64Encode(composed)}');

        final c = await _Frame.decode(composed);
        int px(double v) => (v * dpr).round();
        expect(c.width, px(300), reason: 'عرض الناتج لازم = عرض الصندوق × dpr');
        expect(c.height, px(150), reason: 'ارتفاع الناتج لازم = ارتفاع الصندوق × dpr');
        _expectRed(c, 'compose: نص الفيديو');
        final mark = c.at(px(10), px(10));
        expect(mark.isBlue, isTrue,
            reason: '[compose] العلامة المائية مش ظاهرة: البكسل (10,10) = $mark');
        final left = c.at(px(25), px(75));
        expect(left.isBlack, isTrue,
            reason: '[compose] الشريط الأيسر المفروض أسود لكنه $left');
        final right = c.at(px(275), px(75));
        expect(right.isBlack, isTrue,
            reason: '[compose] الشريط الأيمن المفروض أسود لكنه $right');
      } finally {
        await h.dispose();
      }
    },
    skip: !onIos,
    timeout: const Timeout(Duration(minutes: 3)),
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
      betterPlayerDataSource:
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
        'حدث initialized من المشغّل (الفيديو ما اشتغلش؟)');
    return h;
  }

  Future<void> seekAndSettle(WidgetTester tester, int ms) async {
    await controller.seekTo(Duration(milliseconds: ms));
    await tester.pump(const Duration(milliseconds: 700));
  }

  Future<_Frame> capture(String label) async =>
      _Frame.decode(await captureBytes(label));

  Future<Uint8List> captureBytes(String label) async {
    final vpc = controller.videoPlayerController;
    expect(vpc, isNotNull, reason: '[$label] videoPlayerController is null');
    // لو الـ native رجّع خطأ (NO_FRAME/NO_OUTPUT/...) هيطلع PlatformException
    // برسالة فيها السبب ويفشّل الاختبار بيها.
    final png = await vpc!.captureFrame();
    expect(png, isNotNull, reason: '[$label] captureFrame() رجّع null');
    expect(png!.isNotEmpty, isTrue, reason: '[$label] captureFrame() رجّع bytes فاضية');
    // للتشخيص: الـ PNG صغير (لون واحد) فبنطبعه base64 عشان تقدر تشوفه لو فشل.
    debugPrint('FRAME_PNG_BASE64[$label]: ${base64Encode(png)}');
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
