import 'dart:math' as math;

import 'package:flutter/services.dart' show DeviceOrientation, SystemChrome;
import 'package:flutter/widgets.dart';

/// الاتجاهات المسموحة داخل شاشات المشغّل: رأسي + أفقي بالاتجاهين.
/// الشاشة بتلف مع التليفون (وبتحترم قفل التدوير بتاع النظام).
/// الرأسي المقلوب مستبعد لأن أغلب الآيفونات مش بتدعمه.
class PlayerOrientations {
  PlayerOrientations._();

  static const List<DeviceOrientation> allowed = [
    DeviceOrientation.portraitUp,
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ];

  static const List<DeviceOrientation> portraitOnly = [
    DeviceOrientation.portraitUp,
  ];

  static const List<DeviceOrientation> landscapeOnly = [
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ];

  /// زر "لف الشاشة": يقلب للاتجاه التاني ويثبّته، حتى لو التدوير مقفول في
  /// التليفون. التثبيت بيفضل لحد ما الطالب يخرج من المشغّل (شاشات الخروج
  /// بترجّع اتجاهات التطبيق العادية بنفسها).
  static Future<void> toggle(BuildContext context) {
    final isPortrait =
        MediaQuery.orientationOf(context) == Orientation.portrait;
    return SystemChrome.setPreferredOrientations(
        isPortrait ? landscapeOnly : portraitOnly);
  }
}

/// مساحة النظام (taskbar / شريط التنقل / الـ gesture area) اللي لازم أدوات
/// تحكم المشغّل تبعد عنها.
///
/// المشكلة: المشغّلات بتشتغل في `immersiveSticky`، ففي الوضع ده أندرويد بيبلّغ
/// فلاتر إن الـ insets = 0 (`viewPadding.bottom == 0`). على تابلت سامسونج /
/// Android 12L+ الـ Taskbar بيفضل ظاهر فوق التطبيق، فأي أداة تحكم مرسومة
/// في آخر الشاشة (شريط التقدم، السرعة، الجودة) بتختفي وراه.
///
/// الحل: ناخد أكبر قيمة من كل مصادر الـ insets المتاحة، وعلى الشاشات الكبيرة
/// (التابلت) نضمن حد أدنى بحجم الـ Taskbar حتى لو النظام قال 0.
class PlayerInsets {
  PlayerInsets._();

  /// ارتفاع الـ Taskbar التقريبي على التابلت (Samsung One UI ≈ 56–64dp)
  /// + هامش أمان صغير.
  static const double tabletTaskbarHeight = 72;

  /// أقصر ضلع للشاشة (dp) من عنده نعتبر الجهاز تابلت.
  static const double tabletShortestSide = 600;

  /// أقل مساحة نظام لازم نتجنبها، بالـ dp.
  static EdgeInsets systemInsets(BuildContext context) {
    final mq = MediaQuery.of(context);
    final p = mq.padding;
    final vp = mq.viewPadding;
    final g = mq.systemGestureInsets;

    var bottom = math.max(p.bottom, math.max(vp.bottom, g.bottom));
    if (mq.size.shortestSide >= tabletShortestSide) {
      bottom = math.max(bottom, tabletTaskbarHeight);
    }

    return EdgeInsets.fromLTRB(
      math.max(p.left, vp.left),
      math.max(p.top, vp.top),
      math.max(p.right, vp.right),
      bottom,
    );
  }
}

/// بديل لـ [SafeArea] مخصص للـ bottom sheets داخل المشغّل: بيضمن إن آخر عنصر
/// في القائمة (الجودة / السرعة) مايتغطاش بالـ Taskbar.
class PlayerSafeArea extends StatelessWidget {
  const PlayerSafeArea({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: PlayerInsets.systemInsets(context),
      child: child,
    );
  }
}
