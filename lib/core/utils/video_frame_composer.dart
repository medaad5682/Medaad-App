import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

/// يركّب لقطة الفيديو (PNG جاية من الـ native على iOS) مع طبقة شفافة
/// (العلامة المائية) في صورة PNG واحدة بنفس أبعاد الـ boundary.
///
/// على iOS الفيديو بيترسم بـ AVPlayerLayer داخل UiKitView، فـ
/// RepaintBoundary.toImage() مش بيشوفه (بيطلع أسود). عشان كده بناخد الإطار
/// من الـ native، وبناخد العلامة المائية لوحدها من Flutter، وبنجمعهم هنا.
class VideoFrameComposer {
  VideoFrameComposer._();

  /// [boxSize] بالـ logical pixels (حجم الـ RepaintBoundary).
  /// [fit] لازم يطابق videoGravity الفعلية على iOS:
  /// aspect => BoxFit.contain ، fill => BoxFit.cover.
  static Future<Uint8List> compose({
    required Uint8List frameBytes,
    required Size boxSize,
    required double pixelRatio,
    required BoxFit fit,
    ui.Image? overlay,
  }) async {
    final outW = (boxSize.width * pixelRatio).round();
    final outH = (boxSize.height * pixelRatio).round();
    final outSize = Size(outW.toDouble(), outH.toDouble());

    final codec = await ui.instantiateImageCodec(frameBytes);
    final frameInfo = await codec.getNextFrame();
    final frame = frameInfo.image;
    codec.dispose();

    final imgSize = Size(frame.width.toDouble(), frame.height.toDouble());
    final fitted = applyBoxFit(fit, imgSize, outSize);
    final src = Alignment.center.inscribe(fitted.source, Offset.zero & imgSize);
    final dst = Alignment.center.inscribe(fitted.destination, Offset.zero & outSize);

    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawRect(
      Offset.zero & outSize,
      ui.Paint()..color = const Color(0xFF000000),
    );
    canvas.drawImageRect(
      frame,
      src,
      dst,
      ui.Paint()..filterQuality = FilterQuality.high,
    );
    if (overlay != null) {
      canvas.drawImageRect(
        overlay,
        Offset.zero &
            Size(overlay.width.toDouble(), overlay.height.toDouble()),
        Offset.zero & outSize,
        ui.Paint()..filterQuality = FilterQuality.high,
      );
    }

    final picture = recorder.endRecording();
    final composed = await picture.toImage(outW, outH);
    final byteData = await composed.toByteData(format: ui.ImageByteFormat.png);

    frame.dispose();
    composed.dispose();
    picture.dispose();

    if (byteData == null) {
      throw Exception('Failed to encode composed frame to PNG');
    }
    return byteData.buffer.asUint8List();
  }
}
