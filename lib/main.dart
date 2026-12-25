import 'dart:async';
import 'dart:io';
import 'package:Medaad/app.dart';
import 'package:Medaad/core/services/widgets/restart_widget.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:flutter/foundation.dart';

import 'core/services/app_state.dart';
import 'core/services/crash_reporter.dart';
import 'core/services/platform_headers.dart';
import 'core/services/storage_service.dart';
import 'core/services/windows_security/security_config.dart';
import 'core/services/windows_security/security_monitor.dart';
import 'core/services/windows_security/security_policy.dart';
import 'core/services/windows_security/focus_guard.dart'; // 🔒 [الجزء 5]
import 'core/services/windows_security/win32_bindings.dart';
import 'core/theme/app_theme_config.dart';

// 🪟 نسخة Windows: لا Firebase ولا إشعارات ولا فحوصات أمان أندرويد/iOS ولا
// خدمات خلفية. الأخطاء تُرسل للسيرفر عبر CrashReporter (بديل Crashlytics).
// طبقة الأمان الخاصة بـ Windows نفسه (استبعاد التسجيل + حد أدنى لإصدار
// Windows + كشف VM/debugger/Frida) موجودة في core/services/windows_security/.

/// حماية استبعاد الشاشة من التسجيل (WDA_EXCLUDEFROMCAPTURE) محتاجة build
/// 19041 (Windows 10 version 2004) أو أحدث. بما إن الحماية دي بتتطبق على
/// التطبيق كله طول وقت تشغيله (مش toggle لكل شاشة)، فأي جهاز أقدم من كده
/// هيشتغل من غيرها طول الوقت من غير ما حد يعرف — فبنرفض فتح التطبيق من
/// الأساس بدل كده، برسالة واضحة وصادقة (مش فشل اتصال وهمي، لأن ده مش محاولة
/// تحايل من حد، ده مجرد جهاز قديم ومحتاج تحديث فعلي).
const int _minimumWindowsBuild = 19041;

final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();
final GlobalKey<ScaffoldMessengerState> snackbarKey =
    GlobalKey<ScaffoldMessengerState>();

/// إشارة "وصلت SplashScreen لوجهتها النهائية" (LoginScreen أو MainWrapper).
/// تستدعيها SplashScreen من نقطة خروج واحدة (_navigateToFinalDestination).
class AppReadySignal {
  AppReadySignal._();
  static final AppReadySignal instance = AppReadySignal._();

  final Completer<void> _completer = Completer<void>();

  bool get isReady => _completer.isCompleted;

  /// آمنة للاستدعاء أكثر من مرة.
  void markReady() {
    if (!_completer.isCompleted) _completer.complete();
  }

  /// تنتظر الجاهزية بحد أقصى 15 ثانية (لا تعلّق أبداً).
  Future<void> get future => _completer.future.timeout(
        const Duration(seconds: 15),
        onTimeout: () {},
      );
}

/// ✅ [FIX] تهيئة التخزين (Hive + مفتاح التشفير) تتم بعد runApp() بدون انتظار.
/// main.dart لا يفتح أي صندوق (Box): كل صندوق يُفتح من المكان الذي يحتاجه
/// (settings_box من AppState، auth_box من SplashScreen، pdf_drawings_db من
/// PdfAnnotationStore عند فتح أول PDF). القفل داخل StorageService.openBox()
/// يضمن عدم فتح نفس الصندوق مرتين عند الطلب المتزامن.
Future<void> _initStorageAfterAppReady() async {
  try {
    await StorageService.ensureInitialized();
  } catch (e, st) {
    debugPrint(
        '⚠️ Storage initialization failed (non-fatal, app already running): $e');
    await CrashReporter.instance.recordError(
      e,
      st,
      reason: 'Deferred storage init failed after runApp()',
      fatal: false,
    );
  }
}

/// 🔒 [الجزء 1] لوج الإقلاع (startup.log) بقى مقفول في نسخ الـ release لأنه
/// بيكتب على ديسك الطالب تفاصيل داخلية (حالة الحماية، أخطاء، stack traces)
/// تساعد أي حد يدرس التطبيق. لو احتجته في تشخيص مشكلة عند طالب، ابنِ نسخة
/// تشخيصية بـ:  flutter build windows --release --dart-define=STARTUP_LOG=true
// ⚠️ مؤقت: SecurityPolicy.verboseLog = true بيشغّل اللوج في الـ release كمان.
const bool _kStartupLog = bool.fromEnvironment('STARTUP_LOG',
    defaultValue: SecurityPolicy.verboseLog || !kReleaseMode);

// 🔧 DIAGNOSTIC: startup checkpoints written to %LOCALAPPDATA%/Medaad/startup.log
String _trim(Object? stack, [int max = 3000]) {
  final text = stack?.toString() ?? '(no stack)';
  return text.length <= max ? text : '${text.substring(0, max)}\n...(truncated)';
}

void _startupLog(String msg) {
  if (!_kStartupLog) return;
  try {
    final base = Platform.environment['LOCALAPPDATA'];
    if (base == null || base.isEmpty) return;
    final sep = Platform.pathSeparator;
    final dir = Directory('$base${sep}Medaad');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    File('$base${sep}Medaad${sep}startup.log').writeAsStringSync(
      '${DateTime.now().toIso8601String()}  [dart] $msg\n',
      mode: FileMode.append,
      flush: true,
    );
  } catch (_) {}
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  _startupLog('dart main entered');
  // 🔧 DIAGNOSTIC: mirror every debugPrint in the app into the log file.
  final DebugPrintCallback originalDebugPrint = debugPrint;
  if (_kStartupLog) {
    debugPrint = (String? message, {int? wrapWidth}) {
      originalDebugPrint(message, wrapWidth: wrapWidth);
      if (message != null && message.isNotEmpty) {
        _startupLog('print: $message');
      }
    };
  }

  // 🪟 أول حاجة بتحصل: فحص إصدار Windows (فحص صادق وواضح، مش جزء من طبقة
  // "الفشل الهادئ" الخاصة بـ VM/debugger/Frida — ده مجرد متطلب توافق عادي).
  final buildNumber = Win32Bindings.getWindowsBuildNumber();
  _startupLog('windows build=$buildNumber');
  if (buildNumber == null || buildNumber < _minimumWindowsBuild) {
    runApp(const _UnsupportedWindowsApp());
    return;
  }

  // 🪟 حماية استبعاد الشاشة من أي تسجيل (OBS / Game Bar / مشاركة شاشة Zoom
  // أو Teams...) — تُطبَّق مرة واحدة على عمر التطبيق كله طالما الجهاز بيدعمها
  // (وهو مؤكد بيدعمها بما إننا عدّينا فحص الإصدار فوق).
  if (!Win32Bindings.applyScreenCaptureProtection()) {
    debugPrint('⚠️ applyScreenCaptureProtection() failed despite passing the '
        'Windows version check — continuing without screen-capture '
        'protection rather than blocking the app.');
  }

  // 🔒 [الجزء 5] التطبيق كله ملء شاشة وفوق كل حاجة من لحظة الفتح، مش بس أثناء
  // الفيديو. fail-open: لو فشلت، التطبيق يشتغل عادي في نافذة طبيعية.
  if (!Win32Bindings.enterKioskMode()) {
    debugPrint('⚠️ enterKioskMode() failed — continuing in normal windowed '
        'mode rather than blocking the app.');
  }
  // بداية مراقبة فقد التركيز على مستوى التطبيق كله (راجع focus_guard.dart
  // للتفاصيل والتحذير الصريح بخصوص حدودها).
  FocusGuard.instance.start();

  runZonedGuarded<Future<void>>(() async {
    // 🪟 الـ secret بيتفك ويترجع من كود native (app_secret_channel.cpp)،
    // مش من Dart. لازم تنتهي قبل أي طلب API (قبل runApp بالظبط لضمان كده).
    _startupLog('zone entered');
    WidgetsBinding.instance.platformDispatcher.onError = (e, st) {
      _startupLog('PLATFORM ERROR: ${e.runtimeType}: $e');
      _startupLog('PLATFORM STACK:\n${_trim(st)}');
      return false;
    };
    // 🔒 [حماية الذاكرة - بند 1] فحص تشخيصي بس وقت الإقلاع — بيتأكد إن
    // القناة شغّالة ومعاها قيمة، من غير ما يخزّن السر نفسه في أي مكان. كل
    // طلب API بعد كده بيجيب السر طازة من native وقت إرساله (راجع
    // platform_headers.dart و api_client.dart).
    final nativeSecretOk = await PlatformHeaders.verifyNativeChannel();
    _startupLog('native secret channel ok=$nativeSecretOk');
    // 🛡️ إعدادات فحوصات الأمان من السيرفر (لوحة السوبر أدمن): بنسأل في كل فتحة،
    // بالتوازي مع باقي التهيئة. الفحوصات بتستنى نتيجتها (بحد أقصى ثواني)،
    // ولو السيرفر مردّش الافتراضي كله مفعّل.
    SecurityConfig.instance.start();
    // 🔓 رقم تشغيل البناء (بيتحط من الـ CI عبر --dart-define=BUILD_RUN=...) بيتبعت مع
    // كل بلاغ كـ custom key، عشان تعرف أنهي symbols تستخدم لفك الـ stack بالظبط
    // (workflow: Symbolize Stack Trace). فاضي لو البناء محلي.
    const buildRun = String.fromEnvironment('BUILD_RUN');
    if (buildRun.isNotEmpty) {
      unawaited(CrashReporter.instance.setCustomKey('build_run', buildRun));
    }
    if (!nativeSecretOk) {
      debugPrint('⚠️ APP_SECRET is empty (native channel returned nothing) '
          '— the server will reject every request.');
    }

    FlutterError.onError = _handleFlutterFatalError;
    _startupLog('flutter error handler set');

    // مشغل الفيديو (media_kit / libmpv)
    MediaKit.ensureInitialized();
    _startupLog('MediaKit initialized');

    // ✅ [FIX] اللغة/الثيم: قراءة سريعة غير مشفّرة (SharedPreferences) قبل
    // runApp() حتى يُرسم أول إطار باللغة والثيم الصحيحين دون وميض. لا نستدعي
    // initTheme()/initLocale() الكاملتين هنا لأنهما تفتحان settings_box عبر
    // StorageService (ينتظر أول إطار) — تُستدعيان بعد runApp() أدناه.
    await AppState().initLocaleFast();
    _startupLog('locale fast done');
    await AppState().initThemeFast();
    _startupLog('theme fast done');
    // 🎨 ألوان التطبيق المخصصة من لوحة الأدمن: قراءة سريعة من الكاش المحلي.
    await AppThemeConfig.loadFast();
    _startupLog('app theme config loaded');

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _startupLog('FIRST FRAME rendered');
    });
    _startupLog('calling runApp');
    runApp(
      const RestartWidget(
        child: EduVantageApp(),
      ),
    );
    _startupLog('runApp returned');

    // المصدر الرسمي للتفضيل (من Hive) بعد runApp() — fire-and-forget.
    unawaited(AppState().initTheme());
    unawaited(AppState().initLocale());
    unawaited(_initStorageAfterAppReady());

    // 🪟 فحص VM/debugger/Frida: فورًا ثم كل 5 ثواني طول عمر التطبيق.
    SecurityMonitor.instance.start();
  }, (error, stack) async {
    _startupLog('ZONE ERROR: ${error.runtimeType}: $error');
    _startupLog('ZONE STACK:\n${_trim(stack)}');
    // أخطاء Dart غير الملتقطة (خارج إطار Flutter)
    if (_isBenignVideoPlayerError(error)) {
      debugPrint(
          '⚠️ Downgrading benign video-player PlatformException(VideoError) to non-fatal: $error');
      await CrashReporter.instance.recordError(error, stack, fatal: false);
      return;
    }
    await CrashReporter.instance.recordError(error, stack, fatal: true);
  });
}

/// أخطاء المشغل العابرة (PlatformException(VideoError)) نُسجّلها كغير قاتلة.
bool _isBenignVideoPlayerError(Object error) {
  if (error is! PlatformException) return false;
  return error.code == 'VideoError';
}

Future<void> _handleFlutterFatalError(FlutterErrorDetails details) async {
  _startupLog('FLUTTER ERROR: ${details.exception.runtimeType}: ${details.exception}');
  _startupLog('FLUTTER LIBRARY: ${details.library}');
  _startupLog('FLUTTER CONTEXT: ${details.context}');
  _startupLog('FLUTTER STACK:\n${_trim(details.stack)}');
  FlutterError.presentError(details);
  if (_isBenignVideoPlayerError(details.exception)) {
    await CrashReporter.instance
        .recordError(details.exception, details.stack, fatal: false);
    return;
  }
  await CrashReporter.instance.recordFlutterFatalError(details);
}

/// 🪟 تُعرض بدل التطبيق العادي بالكامل لو إصدار Windows أقدم من المطلوب.
/// شجرة widgets مستقلة تمامًا (مفيش اعتماد على AppLocalizations ولا AppColors
/// ولا أي جزء من التطبيق الأساسي) عشان تفضل شغّالة حتى لو حصل أي مشكلة في
/// التهيئة العادية.
class _UnsupportedWindowsApp extends StatelessWidget {
  const _UnsupportedWindowsApp();

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        backgroundColor: const Color(0xFF0E1013),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: const [
                Icon(Icons.desktop_access_disabled_rounded,
                    color: Colors.white54, size: 56),
                SizedBox(height: 20),
                Text(
                  'هذا التطبيق يحتاج Windows 10 (إصدار 2004) أو أحدث، أو '
                  'Windows 11.\nمن فضلك حدّث نظام التشغيل عبر Windows Update '
                  'ثم أعد فتح التطبيق.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white70, fontSize: 15, height: 1.6),
                ),
                SizedBox(height: 10),
                Text(
                  'This app requires Windows 10 version 2004 (build 19041) '
                  'or later, or Windows 11.\nPlease update Windows and '
                  'reopen the app.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white38, fontSize: 12, height: 1.5),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
