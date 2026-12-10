// اختبار وحدة (Unit) — بيشتغل على أي نظام (Windows/Linux/macOS) بدون جهاز:
//   flutter test test/video_frame_composer_test.dart
//
// بيتأكد إن VideoFrameComposer بيركّب إطار الفيديو + العلامة المائية صح،
// وإن FrameSanity بيكتشف الصورة السودا.
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:Medaad/core/utils/frame_sanity.dart';
import 'package:Medaad/core/utils/video_frame_composer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<ui.Image> _solid(int w, int h, Color c) async {
  final rec = ui.PictureRecorder();
  final canvas = Canvas(rec);
  canvas.drawRect(
    Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
    Paint()..color = c,
  );
  return rec.endRecording().toImage(w, h);
}

Future<Uint8List> _png(ui.Image image) async {
  final bd = await image.toByteData(format: ui.ImageByteFormat.png);
  return bd!.buffer.asUint8List();
}

class _Decoded {
  _Decoded(this.width, this.height, this._data);
  final int width;
  final int height;
  final ByteData _data;

  /// [r, g, b, a]
  List<int> at(int x, int y) {
    final i = (y * width + x) * 4;
    return [
      _data.getUint8(i),
      _data.getUint8(i + 1),
      _data.getUint8(i + 2),
      _data.getUint8(i + 3),
    ];
  }
}

Future<_Decoded> _decode(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  final img = (await codec.getNextFrame()).image;
  final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  return _Decoded(img.width, img.height, bd!);
}

bool _isRed(List<int> p) => p[0] > 240 && p[1] < 15 && p[2] < 15;
bool _isBlack(List<int> p) => p[0] < 15 && p[1] < 15 && p[2] < 15;
bool _isBlue(List<int> p) => p[2] > 240 && p[0] < 15 && p[1] < 15;

void main() {
  group('VideoFrameComposer', () {
    testWidgets('contain: شريطين أسودين على الجنبين + الفيديو في النص + العلامة فوق',
        (tester) async {
      await tester.runAsync(() async {
        // إطار 160x120 (4:3) أحمر، في صندوق 200x100 (أعرض من 4:3)
        final frame = await _png(await _solid(160, 120, const Color(0xFFFF0000)));

        // طبقة شفافة فيها مربع أزرق 20x20 في الركن الأيسر العلوي
        final rec = ui.PictureRecorder();
        Canvas(rec).drawRect(
          const Rect.fromLTWH(0, 0, 20, 20),
          Paint()..color = const Color(0xFF0000FF),
        );
        final overlay = await rec.endRecording().toImage(200, 100);

        final out = await VideoFrameComposer.compose(
          frameBytes: frame,
          boxSize: const Size(200, 100),
          pixelRatio: 1,
          fit: BoxFit.contain,
          overlay: overlay,
        );
        final d = await _decode(out);

        expect(d.width, 200);
        expect(d.height, 100);
        // contain: scale=min(200/160, 100/120)=0.833 → الفيديو عرضه ~133 من x=33 لـ 167
        expect(_isBlack(d.at(5, 50)), isTrue, reason: 'الشريط الأيسر لازم يبقى أسود');
        expect(_isBlack(d.at(195, 50)), isTrue, reason: 'الشريط الأيمن لازم يبقى أسود');
        expect(_isRed(d.at(100, 50)), isTrue, reason: 'منطقة الفيديو لازم تبقى حمرا');
        expect(_isBlue(d.at(10, 10)), isTrue, reason: 'العلامة المائية لازم تظهر فوق كل حاجة');
      });
    });

    testWidgets('cover: الفيديو بيملا الصندوق كله (من غير شرايط)', (tester) async {
      await tester.runAsync(() async {
        final frame = await _png(await _solid(160, 120, const Color(0xFFFF0000)));
        final out = await VideoFrameComposer.compose(
          frameBytes: frame,
          boxSize: const Size(200, 100),
          pixelRatio: 1,
          fit: BoxFit.cover,
        );
        final d = await _decode(out);
        expect(_isRed(d.at(2, 50)), isTrue);
        expect(_isRed(d.at(197, 50)), isTrue);
        expect(_isRed(d.at(100, 2)), isTrue);
      });
    });

    testWidgets('pixelRatio=2 بيضاعف أبعاد الناتج', (tester) async {
      await tester.runAsync(() async {
        final frame = await _png(await _solid(160, 120, const Color(0xFFFF0000)));
        final out = await VideoFrameComposer.compose(
          frameBytes: frame,
          boxSize: const Size(200, 100),
          pixelRatio: 2,
          fit: BoxFit.contain,
        );
        final d = await _decode(out);
        expect(d.width, 400);
        expect(d.height, 200);
      });
    });
  });

  group('FrameSanity', () {
    testWidgets('صورة سودا → isNearlyBlack = true', (tester) async {
      await tester.runAsync(() async {
        final png = await _png(await _solid(64, 48, const Color(0xFF000000)));
        expect(await FrameSanity.isNearlyBlack(png), isTrue);
      });
    });

    testWidgets('صورة حمرا → مش سودا (سطوع ~76)', (tester) async {
      await tester.runAsync(() async {
        final png = await _png(await _solid(64, 48, const Color(0xFFFF0000)));
        final luma = await FrameSanity.meanLuma(png);
        expect(luma, closeTo(76, 3));
        expect(await FrameSanity.isNearlyBlack(png), isFalse);
      });
    });
  });
}
