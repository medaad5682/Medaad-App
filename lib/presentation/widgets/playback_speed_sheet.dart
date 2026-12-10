import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:Medaad/l10n/generated/app_localizations.dart';

import '../../core/constants/app_colors.dart';
import '../../core/utils/player_insets.dart';

/// حدود ودقة سرعة التشغيل (0.25 → 4 بخطوة 0.05) المشتركة بين المشغلين (better_player_plus و media_kit).
class PlaybackSpeed {
  PlaybackSpeed._();

  static const double min = 0.25;
  static const double max = 4.0;
  static const double step = 0.05;

  /// كل القيم بتتحسب بوحدة 0.05 (عدد صحيح k ⇒ السرعة = k / 20)
  /// علشان 0.25 و 1.75 يبقوا قيم مضبوطة من غير أخطاء كسور عشرية.
  static const int _unitsPerOne = 20;

  static int toUnits(double v) => (v * _unitsPerOne).round();
  static double fromUnits(int k) => k / _unitsPerOne;

  static int get minUnits => toUnits(min);
  static int get maxUnits => toUnits(max);

  /// عدد الخطوات على الشريط (0.25 → 4.0 بخطوة 0.05 = 75 خطوة).
  static int get divisions => maxUnits - minUnits;

  /// يقرّب لأقرب 0.05 داخل الحدود (يمنع قيم زي 1.7500000000000002).
  static double normalize(double v) => fromUnits(toUnits(v.clamp(min, max)));

  /// 1.0 → "1" ، 1.5 → "1.5" ، 1.75 → "1.75"
  static String format(double v) {
    var t = fromUnits(toUnits(v)).toStringAsFixed(2);
    if (t.contains('.')) {
      t = t.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
    }
    return t;
  }

  static bool isWhole(int k) => k % _unitsPerOne == 0;
  static bool isHalf(int k) => k % (_unitsPerOne ~/ 2) == 0;
  static bool isQuarter(int k) => k % (_unitsPerOne ~/ 4) == 0;
}

/// يفتح شيت السرعة. [onSelected] تُستدعى عند انتهاء السحب أو الضغط على
/// (−/+/عادي) فقط — مش مع كل حركة — علشان منبعتش أوامر كتير للمشغل.
Future<void> showPlaybackSpeedSheet({
  required BuildContext context,
  required double current,
  required ValueChanged<double> onSelected,
  Color? backgroundColor,
}) {
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: backgroundColor ?? AppColors.backgroundSecondary,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (_) => PlayerSafeArea(
      child: _PlaybackSpeedSheetBody(initial: current, onSelected: onSelected),
    ),
  );
}

class _PlaybackSpeedSheetBody extends StatefulWidget {
  const _PlaybackSpeedSheetBody({required this.initial, required this.onSelected});

  final double initial;
  final ValueChanged<double> onSelected;

  @override
  State<_PlaybackSpeedSheetBody> createState() => _PlaybackSpeedSheetBodyState();
}

class _PlaybackSpeedSheetBodyState extends State<_PlaybackSpeedSheetBody> {
  /// القيمة المعروضة حالياً على الشريط (بتتغير مع كل حركة).
  late double _value;

  /// آخر قيمة اتبعتت فعلاً للمشغّل.
  ///
  /// ⚠️ لازم تتهيّأ في initState مش بـ `late double _applied = _value;`:
  /// الـ late initializer بيتنفذ أول مرة الحقل يتقرا فيها، وده كان بيحصل جوه
  /// `_commit()` بعد ما `_preview()` غيّرت `_value` — فـ `_applied` كان بياخد
  /// القيمة الجديدة، والشرط `_value == _applied` بيرجّع من غير ما يطبّق، وأول
  /// تغيير بعد فتح الشيت كان بيضيع دايماً.
  late double _applied;

  @override
  void initState() {
    super.initState();
    _value = PlaybackSpeed.normalize(widget.initial);
    _applied = _value;
  }

  void _preview(double v) {
    final n = PlaybackSpeed.normalize(v);
    if (n == _value) return;
    if (PlaybackSpeed.isQuarter(PlaybackSpeed.toUnits(n))) {
      HapticFeedback.selectionClick();
    }
    setState(() => _value = n);
  }

  void _commit() {
    if (_value == _applied) return;
    _applied = _value;
    widget.onSelected(_value);
  }

  void _setAndCommit(double v) {
    _preview(v);
    _commit();
  }

  /// أمان إضافي: لو الشيت اتقفل (سحب لتحت / ضغط برا / زر الرجوع) وفيه قيمة
  /// لسه متطبقتش، نطبقها بدل ما تضيع. بنأجلها microtask لأن استدعاء
  /// setState في الشاشة الأم أثناء dispose ممنوع في فلاتر.
  @override
  void dispose() {
    if (_value != _applied) {
      final v = _value;
      final cb = widget.onSelected;
      _applied = v;
      Future.microtask(() => cb(v));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 40,
            height: 4,
            margin: const EdgeInsets.symmetric(vertical: 10),
            decoration: BoxDecoration(
              color: Colors.white24,
              borderRadius: BorderRadius.circular(4),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                Text(
                  l10n.playbackSpeedTitle,
                  style: TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const Spacer(),
                Directionality(
                  textDirection: TextDirection.ltr,
                  child: Text(
                    '×${PlaybackSpeed.format(_value)}',
                    style: TextStyle(
                      color: AppColors.accentYellow,
                      fontSize: 22,
                      fontWeight: FontWeight.bold,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                TextButton(
                  onPressed: _value == 1.0 ? null : () => _setAndCommit(1.0),
                  child: Text(l10n.normalSpeedLabel),
                ),
              ],
            ),
          ),
          // الأرقام تزيد من الشمال لليمين حتى في الواجهة العربية (زي شريط التقدم).
          Directionality(
            textDirection: TextDirection.ltr,
            child: Row(
              children: [
                IconButton(
                  icon: const Icon(LucideIcons.minus, color: Colors.white),
                  onPressed: _value <= PlaybackSpeed.min
                      ? null
                      : () => _setAndCommit(_value - PlaybackSpeed.step),
                ),
                Expanded(
                  child: _SpeedSlider(
                    value: _value,
                    onChanged: _preview,
                    onChangeEnd: _commit,
                  ),
                ),
                IconButton(
                  icon: const Icon(LucideIcons.plus, color: Colors.white),
                  onPressed: _value >= PlaybackSpeed.max
                      ? null
                      : () => _setAndCommit(_value + PlaybackSpeed.step),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// شريط مرسوم يدوياً علشان مكان الأرقام تحت العلامات يبقى مضبوط بالبكسل
/// (Slider الافتراضي حشوته الداخلية بتختلف حسب نسخة Material).
///
/// الشريط بيعتمد على أحداث اللمس الخام (Listener) مش على GestureDetector:
/// - أحداث الـ pointer (down/move/up/cancel) بتوصل دايماً، فالقيمة بتتطبق
///   عند رفع الإصبع أو إلغاء اللمس حتى لو الجيست اتلغى.
/// - الـ GestureDetector الأفقي كان بيدخل في تنافس (gesture arena) مع سحب
///   الـ bottom sheet الرأسي (سحب للإغلاق)؛ لو السحب كان مايل شوية كان
///   الشيت بياخد اللمسة ونهاية السحب مابتوصلش فالسرعة مابتتطبقش.
/// - الـ EagerGestureRecognizer بيحجز اللمسة فوراً داخل مساحة الشريط
///   فسحب الشيت مايقدرش يسرقها (الشيت لسه بيتسحب من المقبض والعنوان).
class _SpeedSlider extends StatefulWidget {
  const _SpeedSlider({
    required this.value,
    required this.onChanged,
    required this.onChangeEnd,
  });

  final double value;
  final ValueChanged<double> onChanged;
  final VoidCallback onChangeEnd;

  @override
  State<_SpeedSlider> createState() => _SpeedSliderState();
}

class _SpeedSliderState extends State<_SpeedSlider> {
  static const double _hPad = 14;
  static const double _height = 58;

  /// الإصبع النشط حالياً (نتجاهل أي لمسة تانية أثناء السحب).
  int? _activePointer;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final trackW = (width - 2 * _hPad).clamp(1.0, double.infinity);

        double valueAt(double dx) {
          final t = ((dx - _hPad) / trackW).clamp(0.0, 1.0);
          return PlaybackSpeed.min + t * (PlaybackSpeed.max - PlaybackSpeed.min);
        }

        void down(PointerDownEvent e) {
          if (_activePointer != null) return;
          _activePointer = e.pointer;
          widget.onChanged(valueAt(e.localPosition.dx));
        }

        void move(PointerMoveEvent e) {
          if (e.pointer != _activePointer) return;
          widget.onChanged(valueAt(e.localPosition.dx));
        }

        void up(PointerUpEvent e) {
          if (e.pointer != _activePointer) return;
          _activePointer = null;
          widget.onChanged(valueAt(e.localPosition.dx));
          widget.onChangeEnd();
        }

        void cancel(PointerCancelEvent e) {
          if (e.pointer != _activePointer) return;
          _activePointer = null;
          widget.onChangeEnd();
        }

        return RawGestureDetector(
          behavior: HitTestBehavior.opaque,
          gestures: <Type, GestureRecognizerFactory>{
            EagerGestureRecognizer:
                GestureRecognizerFactoryWithHandlers<EagerGestureRecognizer>(
              () => EagerGestureRecognizer(),
              (_) {},
            ),
          },
          child: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: down,
            onPointerMove: move,
            onPointerUp: up,
            onPointerCancel: cancel,
            child: CustomPaint(
              size: Size(width, _height),
              painter: _SpeedSliderPainter(
                value: widget.value,
                hPad: _hPad,
                activeColor: AppColors.accentYellow,
              ),
            ),
          ),
        );
      },
    );
  }
}

class _SpeedSliderPainter extends CustomPainter {
  _SpeedSliderPainter({
    required this.value,
    required this.hPad,
    required this.activeColor,
  });

  final double value;
  final double hPad;
  final Color activeColor;

  static const double _trackY = 16;

  @override
  void paint(Canvas canvas, Size size) {
    final trackW = size.width - 2 * hPad;
    double xOf(double v) =>
        hPad + (v - PlaybackSpeed.min) / (PlaybackSpeed.max - PlaybackSpeed.min) * trackW;

    final thumbX = xOf(value);
    final track = Paint()
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round;

    canvas.drawLine(Offset(hPad, _trackY), Offset(hPad + trackW, _trackY),
        track..color = Colors.white24);
    canvas.drawLine(Offset(hPad, _trackY), Offset(thumbX, _trackY),
        track..color = activeColor);

    // المسافة بين كل علامتين (بالبكسل) — بنخفي التفاصيل الصغيرة لو الشاشة ضيقة
    // علشان الأرقام متتداخلش.
    final stepGap = trackW / PlaybackSpeed.divisions;
    final showMinorTicks = stepGap >= 4;
    final showQuarterLabels = stepGap * 5 >= 30;
    final selectedUnits = PlaybackSpeed.toUnits(value);

    final tick = Paint()..strokeWidth = 1.2;
    for (var k = PlaybackSpeed.minUnits; k <= PlaybackSpeed.maxUnits; k++) {
      final isWhole = PlaybackSpeed.isWhole(k);
      final isHalf = PlaybackSpeed.isHalf(k);
      final isQuarter = PlaybackSpeed.isQuarter(k);
      if (!isQuarter && !showMinorTicks) continue;

      final v = PlaybackSpeed.fromUnits(k);
      final x = xOf(v);
      final len = isWhole ? 11.0 : (isHalf ? 8.0 : (isQuarter ? 6.0 : 3.0));
      tick.color = isWhole
          ? Colors.white70
          : (isHalf ? Colors.white54 : (isQuarter ? Colors.white38 : Colors.white24));
      canvas.drawLine(Offset(x, _trackY + 6), Offset(x, _trackY + 6 + len), tick);

      final showLabel = isWhole || isHalf || (isQuarter && showQuarterLabels);
      if (!showLabel) continue;

      final selected = k == selectedUnits;
      final tp = TextPainter(
        text: TextSpan(
          text: PlaybackSpeed.format(v),
          style: TextStyle(
            color: selected
                ? activeColor
                : (isWhole ? Colors.white : (isHalf ? Colors.white70 : Colors.white54)),
            fontSize: isWhole ? 13 : (isHalf ? 11 : 9.5),
            fontWeight: isWhole || selected ? FontWeight.bold : FontWeight.normal,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(x - tp.width / 2, _trackY + 21));
    }

    canvas.drawCircle(Offset(thumbX, _trackY), 13,
        Paint()..color = activeColor.withValues(alpha: 0.18));
    canvas.drawCircle(Offset(thumbX, _trackY), 9, Paint()..color = activeColor);
  }

  @override
  bool shouldRepaint(_SpeedSliderPainter old) =>
      old.value != value || old.activeColor != activeColor || old.hPad != hPad;
}
