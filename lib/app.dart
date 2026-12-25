import 'package:Medaad/core/services/app_state.dart';
import 'package:Medaad/core/services/windows_security/focus_guard.dart'; // 🔒 [الجزء 5]
import 'package:Medaad/core/services/windows_security/security_error_codes.dart';
import 'package:Medaad/core/services/windows_security/security_monitor.dart';
import 'package:Medaad/core/theme/app_theme.dart';
import 'package:Medaad/l10n/generated/app_localizations.dart';
import 'package:Medaad/main.dart';
import 'package:Medaad/presentation/screens/splash_screen.dart';
import 'package:Medaad/presentation/widgets/app_close_button.dart'; // 🚪 زرار الإغلاق
import 'package:Medaad/presentation/widgets/security_block_overlay.dart';
import 'package:flutter/material.dart';

// 🪟 نسخة Windows: لا مشغل فيديو عائم فوق التطبيق. طبقة أمان Windows الخاصة
// (VM/debugger/Frida) بتتراكب فوق أي شاشة عبر builder: تحت، لما
// SecurityMonitor يكتشف حاجة.
class EduVantageApp extends StatelessWidget {
  const EduVantageApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Locale>(
      valueListenable: AppState().localeNotifier,
      builder: (context, currentLocale, _) {
        return ValueListenableBuilder<ThemeMode>(
          valueListenable: AppState().themeNotifier,
          builder: (context, currentMode, child) {
            return MaterialApp(
              navigatorKey: navigatorKey,
              scaffoldMessengerKey: snackbarKey,
              debugShowCheckedModeBanner: false,
              title: 'مــــداد',

              // اللغة الحالية (تتغير فورياً من AppState)
              locale: currentLocale,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,

              // الثيم (الألوان الفعلية تتحدد من AppColors حسب AppState.isDark)
              theme: AppTheme.darkTheme.copyWith(
                brightness: currentMode == ThemeMode.dark
                    ? Brightness.dark
                    : Brightness.light,
              ),
              themeMode: currentMode,

              // 🪟 تراكب حظر أمني (VM/debugger/Frida) فوق أي شاشة، أيًا كانت،
              // بنفس شكل "خطأ في الاتصال" المعتاد — بدون أي نص يفضح السبب.
              builder: (context, child) {
                return ValueListenableBuilder<SecurityBlockReason?>(
                  valueListenable: SecurityMonitor.instance.blocked,
                  builder: (context, reason, _) {
                    return Stack(
                      children: [
                        // بنحجز مساحة فوق للزرار عشان ما يغطيش أزرار الشاشات
                        // (AppBar و SafeArea بينزلوا تلقائيًا).
                        if (child != null)
                          MediaQuery(
                            data: MediaQuery.of(context).copyWith(
                              padding: MediaQuery.of(context)
                                  .padding
                                  .copyWith(top: 40),
                            ),
                            child: child,
                          ),
                        if (reason != null)
                          Positioned.fill(
                            child: SecurityBlockOverlay(reason: reason),
                          ),
                        // 🔒 [الجزء 5] تحذير فقد التركيز على مستوى التطبيق
                        // كله: بيبان فورًا لما نافذة تانية تبقى المتصدرة،
                        // وبيختفي لو التركيز رجع. لو فضل التركيز غايب،
                        // FocusGuard بيقفل التطبيق بالكامل بعد مهلة قصيرة
                        // (راجع focus_guard.dart) — مش بس يشيل التحذير ده.
                        ValueListenableBuilder<bool>(
                          valueListenable: FocusGuard.instance.warningVisible,
                          builder: (context, warning, _) {
                            if (!warning) return const SizedBox.shrink();
                            return Positioned.fill(
                              child: ColoredBox(
                                color: Colors.black.withOpacity(0.92),
                                child: Center(
                                  child: Padding(
                                    padding: const EdgeInsets.all(24.0),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        const Icon(Icons.warning_rounded,
                                            color: Colors.amber, size: 48),
                                        const SizedBox(height: 16),
                                        // ⚠️ نص عربي مباشر عمدًا، زي الملحوظة
                                        // المطابقة في video_player_screen.dart
                                        // (مفيش مفتاح ترجمة جاهز لده).
                                        const Text(
                                          'التطبيق فقد التركيز — هيتقفل '
                                          'تلقائيًا لو مرجعتش له',
                                          style: TextStyle(
                                              color: Colors.white,
                                              fontSize: 18),
                                          textAlign: TextAlign.center,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                        // 🚪 زرار إغلاق آمن (بديل Alt+F4). آخر عنصر في الـ Stack
                        // عشان يفضل ظاهر فوق أي شاشة، حتى شاشة الحظر الأمني.
                        const AppCloseButton(),
                      ],
                    );
                  },
                );
              },

              home: const SplashScreen(),
            );
          },
        );
      },
    );
  }
}
