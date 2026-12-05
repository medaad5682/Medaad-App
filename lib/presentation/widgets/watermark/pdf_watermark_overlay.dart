import 'dart:math';

import 'package:flutter/material.dart';

import '../../../data/models/watermark_config.dart';

/// 💧 علامة مائية ملفات PDF (ودجت مشتركة تتحكم بها إعدادات المدرس).
///
///  - layout = center : [count] نصوص مائلة موزعة رأسياً في منتصف الصفحة (spaceEvenly)
///                      — هذا هو الشكل القديم بالظبط (نصّان بزاوية -0.5 راديان).
///  - layout = tiled  : نصوص مكررة على كامل الشاشة بترتيب متدرّج (CustomPaint).
///
/// ضعها فوق عارض الـ PDF داخل Stack. تتجاهل اللمس.
class PdfWatermarkOverlay extends StatelessWidget {
  final WatermarkPdfConfig config;
  final String text;

  const PdfWatermarkOverlay({
    super.key,
    required this.config,
    required this.text,
  });

  @override
  Widget build(BuildContext context) {
    if (!config.enabled || text.isEmpty) return const SizedBox.shrink();

    final radians = config.angle * pi / 180;
    final color = Colors.grey.shade700;

    if (config.layout == 'tiled') {
      return IgnorePointer(
        child: RepaintBoundary(
          child: CustomPaint(
            size: Size.infinite,
            painter: _TiledWatermarkPainter(
              text: text,
              fontSize: config.size,
              color: color.withOpacity(config.opacity),
              radians: radians,
            ),
          ),
        ),
      );
    }

    return IgnorePointer(
      child: Center(
        child: Opacity(
          opacity: config.opacity,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: List.generate(
              config.count,
              (index) => Transform.rotate(
                angle: radians,
                child: Text(
                  text,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: config.size,
                    fontWeight: FontWeight.w700,
                    color: color,
                    decoration: TextDecoration.none,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TiledWatermarkPainter extends CustomPainter {
  final String text;
  final double fontSize;
  final Color color;
  final double radians;

  _TiledWatermarkPainter({
    required this.text,
    required this.fontSize,
    required this.color,
    required this.radians,
  });

  // سقف عدد البلاطات حفاظاً على الأداء
  static const int _maxTiles = 400;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;

    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontSize: fontSize,
          fontWeight: FontWeight.w700,
          color: color,
          decoration: TextDecoration.none,
        ),
      ),
      textAlign: TextAlign.center,
      textDirection: TextDirection.ltr,
    )..layout();

    var cellW = painter.width + fontSize * 2.5;
    var cellH = painter.height + fontSize * 3.5;

    // لو الخلايا صغيرة جداً (نص قصير وخط صغير) نكبّرها حتى لا يزيد العدد عن السقف
    final estimated = (size.width / cellW + 2) * (size.height / cellH + 2);
    if (estimated > _maxTiles) {
      final k = sqrt(estimated / _maxTiles);
      cellW *= k;
      cellH *= k;
    }

    final cols = (size.width / cellW).ceil() + 2;
    final rows = (size.height / cellH).ceil() + 2;

    canvas.save();
    canvas.clipRect(Offset.zero & size);
    for (var r = -1; r < rows; r++) {
      final rowOffset = r.isOdd ? cellW / 2 : 0.0;
      for (var c = -1; c < cols; c++) {
        final cx = c * cellW + rowOffset + cellW / 2;
        final cy = r * cellH + cellH / 2;
        canvas.save();
        canvas.translate(cx, cy);
        canvas.rotate(radians);
        painter.paint(canvas, Offset(-painter.width / 2, -painter.height / 2));
        canvas.restore();
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _TiledWatermarkPainter old) =>
      old.text != text ||
      old.fontSize != fontSize ||
      old.color != color ||
      old.radians != radians;
}
