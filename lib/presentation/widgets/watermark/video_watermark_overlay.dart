import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';

import '../../../data/models/watermark_config.dart';

/// 💧 علامة مائية الفيديو (ودجت واحدة مشتركة بين كل المشغلات).
///
/// تحل محل النسخ القديمة المكررة في المشغلات الأربعة. تتحكم بها إعدادات المدرس:
///   - [WatermarkVideoConfig.enabled]  : إظهار/إخفاء
///   - [WatermarkVideoConfig.motion]   : static (ثابتة) | jump (تنتقل عشوائياً)
///   - [WatermarkVideoConfig.intervalSec] / [glideSec] : سرعة التنقل
///   - [position] : مكان الثبات (ومكان البداية في وضع jump)
///   - [size] / [opacity] / [bg]
///
/// ضعها كابن مباشر لـ Stack (تملأ المساحة وتتجاهل اللمس). [scale] لتصغيرها في
/// النافذة العائمة. التنقل العشوائي نفسه القديم: Alignment بين -0.8 و 0.8.
class VideoWatermarkOverlay extends StatefulWidget {
  final WatermarkVideoConfig config;
  final String text;
  final double scale;

  /// نسبة عرض/ارتفاع الفيديو. في الوضع الرأسي الفيديو بيبقى شريط في نص
  /// الشاشة، فبنحصر حركة العلامة المائية جوه مساحة الفيديو بدل المساحات
  /// السوداء. في الأفقي السلوك زي ما هو (ملء الشاشة).
  final double? videoAspectRatio;

  const VideoWatermarkOverlay({
    super.key,
    required this.config,
    required this.text,
    this.scale = 1.0,
    this.videoAspectRatio,
  });

  @override
  State<VideoWatermarkOverlay> createState() => _VideoWatermarkOverlayState();
}

class _VideoWatermarkOverlayState extends State<VideoWatermarkOverlay> {
  final Random _random = Random();
  Timer? _timer;
  late Alignment _alignment;

  Alignment get _basePosition {
    final xy = widget.config.alignmentXY;
    return Alignment(xy[0], xy[1]);
  }

  @override
  void initState() {
    super.initState();
    _alignment = _basePosition;
    _syncTimer();
  }

  @override
  void didUpdateWidget(covariant VideoWatermarkOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.config != widget.config) {
      if (widget.config.motion != 'jump') {
        _alignment = _basePosition;
      }
      _syncTimer();
    }
  }

  void _syncTimer() {
    _timer?.cancel();
    _timer = null;
    final cfg = widget.config;
    if (!cfg.enabled || cfg.motion != 'jump') return;

    final ms = (cfg.intervalSec * 1000).round().clamp(1000, 60000);
    _timer = Timer.periodic(Duration(milliseconds: ms), (_) {
      if (!mounted) return;
      setState(() {
        _alignment = Alignment(
          (_random.nextDouble() * 1.6) - 0.8,
          (_random.nextDouble() * 1.6) - 0.8,
        );
      });
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cfg = widget.config;
    if (!cfg.enabled || widget.text.isEmpty) return const SizedBox.shrink();

    final s = widget.scale;
    final glideMs = cfg.motion == 'jump' ? (cfg.glideSec * 1000).round() : 0;

    final Widget overlay = AnimatedAlign(
      alignment: _alignment,
      duration: Duration(milliseconds: glideMs),
      child: IgnorePointer(
        child: Padding(
          padding: EdgeInsets.all(6 * s),
          child: Container(
            padding: EdgeInsets.symmetric(horizontal: 10 * s, vertical: 2 * s),
            decoration: BoxDecoration(
              color: cfg.bg ? Colors.black.withOpacity(0.6) : Colors.transparent,
              borderRadius: BorderRadius.circular(8 * s),
            ),
            child: Text(
              widget.text,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Colors.white.withOpacity(cfg.opacity),
                fontWeight: FontWeight.bold,
                fontSize: cfg.size * s,
                decoration: TextDecoration.none,
                shadows: cfg.bg
                    ? null
                    : const [Shadow(blurRadius: 3, color: Colors.black54)],
              ),
            ),
          ),
        ),
      ),
    );

    final ar = widget.videoAspectRatio;
    if (ar != null &&
        ar > 0 &&
        MediaQuery.orientationOf(context) == Orientation.portrait) {
      return Center(child: AspectRatio(aspectRatio: ar, child: overlay));
    }
    return overlay;
  }
}
