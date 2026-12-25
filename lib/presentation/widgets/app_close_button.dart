// 🚪 زرار إغلاق التطبيق — بديل آمن لـ Alt+F4 (التطبيق شغال بدون إطار/زرار X
// لأنه في وضع ملء الشاشة، فالطالب كان مضطر يستخدم Alt+F4 أو شريط المهام).
//
// "آمن" هنا معناه:
//  1) تأكيد قبل الإغلاق (عشان ضغطة بالغلط ما تقفلش الدرس/الفيديو).
//  2) بنوقف FocusGuard الأول، عشان ما يتداخلش مع الإغلاق.
//  3) بنقفل Hive (بيانات التطبيق المحلية) بشكل نضيف.
//  4) بنبعت WM_CLOSE لنافذتنا (نفس اللي Alt+F4 بيعمله) فالـ engine بيقفل
//     بنضافة، مش exit(0) المفاجئ. exit(0) بس كـ fallback لو النافذة ما اتقفلتش.
//
// ⚠️ ده مش بيمنع Alt+F4 — Alt+F4 هو آلية Windows نفسها وبتفضل شغالة (منع
// الكيبورد على مستوى النظام محتاج global hook وده مرفوض عمدًا، راجع الملاحظة
// السابقة). الزرار ده بس بيدّي طريق إغلاق واضح ونضيف جوه التطبيق.

import 'dart:async';
import 'dart:io';

import 'package:Medaad/core/services/windows_security/focus_guard.dart';
import 'package:Medaad/core/services/windows_security/security_monitor.dart';
import 'package:Medaad/core/services/windows_security/win32_bindings.dart';
import 'package:Medaad/main.dart' show navigatorKey;
import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';

class AppExit {
  AppExit._();

  static bool _dialogOpen = false;
  static bool _closing = false;

  /// بيطلّع نافذة تأكيد، ولو الطالب وافق بيقفل التطبيق بشكل نضيف.
  static Future<void> confirmAndClose() async {
    if (_closing || _dialogOpen) return;

    final ctx = navigatorKey.currentContext;
    // شاشة الحظر الأمني مرسومة فوق الـ Navigator، فنافذة التأكيد هتظهر
    // تحتها ومش هتتشاف. في الحالة دي نقفل على طول.
    if (ctx == null || SecurityMonitor.instance.blocked.value != null) {
      await _closeNow();
      return;
    }

    final isAr = Localizations.localeOf(ctx).languageCode == 'ar';
    _dialogOpen = true;
    bool? confirmed;
    try {
      confirmed = await showDialog<bool>(
        context: ctx,
        barrierDismissible: true,
        builder: (dialogCtx) => AlertDialog(
          title: Text(isAr ? 'إغلاق التطبيق؟' : 'Close the app?'),
          content: Text(isAr
              ? 'هيتم إغلاق التطبيق. تقدر تفتحه تاني في أي وقت.'
              : 'The app will close. You can open it again any time.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogCtx).pop(false),
              child: Text(isAr ? 'إلغاء' : 'Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogCtx).pop(true),
              child: Text(isAr ? 'إغلاق' : 'Close'),
            ),
          ],
        ),
      );
    } finally {
      _dialogOpen = false;
    }

    if (confirmed == true) await _closeNow();
  }

  static Future<void> _closeNow() async {
    if (_closing) return;
    _closing = true;

    // وقّف مراقبة التركيز عشان ما تقفلش/تحذّر وسط الإغلاق.
    FocusGuard.instance.stop();

    // قفل بيانات التطبيق المحلية بنضافة (بحد أقصى ثانية).
    try {
      await Hive.close().timeout(const Duration(seconds: 1));
    } catch (_) {}

    // الطريق النضيف: WM_CLOSE (زي Alt+F4 بالظبط).
    final posted = Win32Bindings.requestCloseOwnWindow();
    if (!posted) {
      exit(0);
    }

    // Fallback: لو النافذة ما اتقفلتش خلال 3 ثواني لأي سبب، اقفل العملية.
    Timer(const Duration(seconds: 3), () => exit(0));
  }
}

/// الزرار نفسه: دايرة صغيرة شبه شفافة في ركن الشاشة. حطه آخر عنصر في الـ
/// Stack بتاع app.dart عشان يفضل ظاهر فوق أي شاشة (حتى شاشة الحظر الأمني،
/// لأن الطالب لازم يقدر يقفل التطبيق في كل الحالات).
class AppCloseButton extends StatefulWidget {
  const AppCloseButton({super.key});

  @override
  State<AppCloseButton> createState() => _AppCloseButtonState();
}

class _AppCloseButtonState extends State<AppCloseButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final isAr = Localizations.localeOf(context).languageCode == 'ar';
    return PositionedDirectional(
      top: 6,
      end: 6,
      child: Semantics(
        button: true,
        label: isAr ? 'إغلاق التطبيق' : 'Close app',
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = false),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: AppExit.confirmAndClose,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 120),
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: _hover
                      ? Colors.red.withOpacity(0.9)
                      : Colors.black.withOpacity(0.45),
                ),
                child: const Icon(Icons.close_rounded,
                    size: 18, color: Colors.white),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
