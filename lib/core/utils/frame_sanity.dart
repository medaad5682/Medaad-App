import 'dart:typed_data';
import 'dart:ui' as ui;

/// فحوصات سلامة سريعة على صورة PNG ملتقطة من الفيديو.
class FrameSanity {
  FrameSanity._();

  /// أي صورة متوسط سطوعها أقل من كده تُعتبر "سودا" (0..255).
  static const double blackThreshold = 2.0;

  /// متوسط السطوع (0..255) بأخذ عينة شبكية [grid]×[grid] بدل قراءة كل
  /// البكسلات (أسرع بكتير ودقيق كفاية لاكتشاف الصورة السودا).
  static Future<double> meanLuma(Uint8List pngBytes, {int grid = 16}) async {
    final codec = await ui.instantiateImageCodec(pngBytes);
    final image = (await codec.getNextFrame()).image;
    final w = image.width;
    final h = image.height;
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    image.dispose();
    codec.dispose();
    if (data == null || w == 0 || h == 0) return 0;

    double sum = 0;
    var n = 0;
    for (var gy = 0; gy < grid; gy++) {
      final y = (((gy + 0.5) * h) / grid).floor().clamp(0, h - 1).toInt();
      for (var gx = 0; gx < grid; gx++) {
        final x = (((gx + 0.5) * w) / grid).floor().clamp(0, w - 1).toInt();
        final i = (y * w + x) * 4;
        sum += 0.299 * data.getUint8(i) +
            0.587 * data.getUint8(i + 1) +
            0.114 * data.getUint8(i + 2);
        n++;
      }
    }
    return n == 0 ? 0 : sum / n;
  }

  static Future<bool> isNearlyBlack(Uint8List pngBytes) async =>
      (await meanLuma(pngBytes)) < blackThreshold;
}
