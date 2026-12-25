// 🔒 [الجزء 5] مراقبة فقد التركيز على مستوى التطبيق كله (مش بس شاشة
// الفيديو زي قبل كده). المطلوب: "لو حد طلع من التطبيق، يتقفل" — يعني لو
// نافذة تانية بقت هي المتصدرة (طالب فتح أداة تسجيل، فتح برنامج تاني، عمل
// Alt+Tab...)، التطبيق يوري تحذير وبعدين يقفل نفسه بالكامل (مش يصغّر، مش
// يفضل في شريط المهام).
//
// ⚠️ تحذير صريح وده مهم: ده مش "منع" برامج تانية من الفتح — ده مش ممكن من
// غير صلاحيات وضع الكشك (Kiosk/Assigned Access) على مستوى النظام، ومفيش
// تطبيق عادي يقدر يفعّلها لنفسه. اللي بيحصل فعليًا هنا: التطبيق نفسه هو
// اللي بيقفل لو حسّ إنه فقد التركيز لفترة. الطالب لسه يقدر يفتح أي برنامج
// تاني وقت ما عايز — بس تطبيقنا مش هيفضل شغال وهو بيعمل كده، وهيحتاج يفتحه
// تاني من الأول لو عايز يكمّل.
//
// فيه مهلة قصيرة (3 ثواني) بين أول لحظة بيتفقد فيها التركيز وبين القفل
// الفعلي، مع تحذير ظاهر طول المهلة دي. ده مقصود ومش تهاون: من غير مهلة، أي
// حاجة عابرة تاخد التركيز نص ثانية (إشعار ويندوز، نافذة صوت/سطوع، أي popup
// من النظام نفسه) كانت هتقفل التطبيق فورًا من غير أي تحذير — تجربة استخدام
// سيئة جدًا لطالب برئ، من غير ما تضيف حماية حقيقية (اللي بيحاول يسرّب فيديو
// فعلًا مش هيفرق معاه 3 ثواني فرق).
//
// ⚠️ القفل عبر exit(0) مباشر ومفاجئ لحد ما — مفيش وقت مضمون لحفظ موضع
// الفيديو أو أي حالة تانية قبل القفل (الحفظ العادي اللي بيحصل أثناء التشغيل
// والـ pause هو الاعتماد الأساسي، مش كود جديد هنا). غير مُختبر على جهاز
// حقيقي، واختباره أولوية قبل أي استخدام إنتاجي.

library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'security_config.dart';
import 'win32_bindings.dart';

class FocusGuard {
  FocusGuard._();
  static final FocusGuard instance = FocusGuard._();

  static const _checkInterval = Duration(milliseconds: 500);
  static const _graceBeforeClose = Duration(seconds: 3);

  Timer? _timer;
  DateTime? _lostAt;

  /// true طول ما التطبيق فاقد التركيز (المفروض تحذير يبان). بترجع false
  /// تلقائيًا لو التركيز رجع قبل ما تخلص المهلة.
  final ValueNotifier<bool> warningVisible = ValueNotifier<bool>(false);

  /// استدعيها مرة واحدة بعد فتح التطبيق (راجع main.dart).
  void start() {
    _timer?.cancel();
    _timer = Timer.periodic(_checkInterval, (_) => _tick());
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
    _lostAt = null;
    warningVisible.value = false;
  }

  void _tick() {
    bool? foreground;
    try {
      foreground = Win32Bindings.isOwnWindowForeground();
    } catch (_) {
      return;
    }
    if (foreground == null) return; // مقدرناش نحدد — fail-open، من غير قفل.

    if (foreground) {
      _lostAt = null;
      if (warningVisible.value) warningVisible.value = false;
      return;
    }

    // 🛡️ مقفول من لوحة التحكم (focus_guard) أو وضع المراقبة الشامل: مفيش تحذير
    // ولا قفل.
    if (!SecurityConfig.instance.enforce('focus_guard')) {
      _lostAt = null;
      if (warningVisible.value) warningVisible.value = false;
      return;
    }

    _lostAt ??= DateTime.now();
    if (!warningVisible.value) warningVisible.value = true;

    if (DateTime.now().difference(_lostAt!) >= _graceBeforeClose) {
      _timer?.cancel();
      exit(0);
    }
  }
}
