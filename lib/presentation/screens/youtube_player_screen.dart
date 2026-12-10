import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:youtube_player_flutter/youtube_player_flutter.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:hive_flutter/hive_flutter.dart';
// ✅ مكتبات الحماية
import 'package:flutter_windowmanager_plus/flutter_windowmanager_plus.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import '../../core/services/audio_protection_service.dart';
import '../../core/services/video_progress_service.dart';

import '../../core/constants/app_colors.dart';
import '../../core/utils/player_insets.dart';
import '../../core/services/app_state.dart';
import '../../core/services/watermark_repository.dart'; // 💧 إعدادات العلامة المائية (الكاش + النص)
import '../../data/models/watermark_config.dart';
import '../widgets/watermark/video_watermark_overlay.dart';
import 'package:Medaad/l10n/generated/app_localizations.dart';
import 'package:Medaad/presentation/widgets/recording_alert_overlay.dart';
import 'package:Medaad/presentation/widgets/directional_icon.dart';

class YoutubePlayerScreen extends StatefulWidget {
  final String videoId;
  final String title;

  /// 💧 إعدادات العلامة المائية من آخر جلب لمحتوى المادة. لو null نقرأ آخر نسخة
  /// محفوظة لـ [subjectId] ثم الافتراضي.
  final WatermarkConfig? watermark;
  final String? subjectId;

  const YoutubePlayerScreen({
    super.key,
    required this.videoId,
    required this.title,
    this.watermark,
    this.subjectId,
  });

  @override
  State<YoutubePlayerScreen> createState() => _YoutubePlayerScreenState();
}

// ✅ إضافة Mixin لمراقبة حالة التطبيق
class _YoutubePlayerScreenState extends State<YoutubePlayerScreen>
    with WidgetsBindingObserver {
  late YoutubePlayerController _controller;

  // ✅ متغيرات الحماية
  final AudioProtectionService _protectionService = AudioProtectionService();
  StreamSubscription? _recordingSubscription;
  bool _isRecordingDetected = false;
  // ✅ [RECORDING-RETRY] true أثناء فحص «إعادة المحاولة» بعد تنبيه التسجيل.
  bool _isCheckingRecording = false;

  // متغيرات العلامة المائية
  WatermarkConfig _wm = WatermarkConfig.defaults;
  String _userIdText = "";

  // ✅ متغير لحالة الإغلاق لمنع أخطاء اللمس
  bool _isDisposing = false;

  // ✅ [RESUME] حفظ تقدّم المشاهدة: بنقرأ آخر موضع محفوظ للفيديو ونعمل seek
  // له أول ما المشغّل يبقى جاهز. المفتاح هو videoId (مفيش lessonId هنا).
  Duration? _savedResumePosition;
  bool _resumeLoaded = false;
  bool _resumeApplied = false;
  DateTime? _progressHoldUntil;

  String get _progressKey => VideoProgressService.youtubeKey(widget.videoId);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this); // ✅ تفعيل المراقب

    // ✅ 1. ملء الشاشة، والاتجاه (رأسي/أفقي) بيتبع وضع التليفون
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    SystemChrome.setPreferredOrientations(PlayerOrientations.allowed);

    // ✅ 2. تفعيل Wakelock لمنع انطفاء الشاشة
    WakelockPlus.enable();

    // ✅ 3. تفعيل الحماية الأمنية
    _initializeProtection();

    // ✅ 4. تحديد إعداد العلامة المائية ونصها (إعدادات المدرس)
    _initWatermark();

    // ✅ 5. إعداد المشغل
    try {
      _controller = YoutubePlayerController(
        initialVideoId: widget.videoId,
        flags: const YoutubePlayerFlags(
          autoPlay: true,
          mute: false,
          hideControls: false,
          forceHD: false,
          isLive: false,
          loop: false,
          enableCaption: false,
          disableDragSeek: false,
        ),
      )..addListener(_playerListener);
      _loadSavedProgress();
    } catch (e, stack) {
      FirebaseCrashlytics.instance
          .recordError(e, stack, reason: 'Youtube Player Init Error');
    }
  }

  // ✅ [RESUME] قراءة آخر موضع محفوظ ثم محاولة تطبيقه.
  Future<void> _loadSavedProgress() async {
    try {
      _savedResumePosition =
          await VideoProgressService.instance.getResumePosition(_progressKey);
    } catch (_) {}
    _resumeLoaded = true;
    _tryApplyResume();
  }

  // ✅ [RESUME] بيتنادى من مكانين (انتهاء القراءة + مستمع المشغّل) وبينفّذ
  // مرة واحدة بس لما الاتنين يبقوا جاهزين: الموضع المحفوظ + المشغّل isReady.
  void _tryApplyResume() {
    if (_resumeApplied || !_resumeLoaded || !mounted || _isDisposing) return;
    try {
      if (!_controller.value.isReady) return;
      _resumeApplied = true;
      final saved = _savedResumePosition;
      if (saved != null && saved > Duration.zero) {
        _progressHoldUntil = DateTime.now().add(const Duration(seconds: 3));
        _controller.seekTo(saved);
      }
    } catch (_) {}
  }

  // ✅ [RESUME] تسجيل موضع التشغيل (throttled جوّا الخدمة، إلا لو force).
  void _trackProgress({bool force = false}) {
    if (!_resumeApplied) return;
    final hold = _progressHoldUntil;
    if (hold != null && DateTime.now().isBefore(hold)) return;
    try {
      final value = _controller.value;
      if (!value.isReady || value.hasError) return;
      VideoProgressService.instance.update(
        _progressKey,
        value.position,
        value.metaData.duration,
        force: force,
      );
    } catch (_) {}
  }

  // ✅ دالة تفعيل الحماية
  Future<void> _initializeProtection() async {
    try {
      // منع Screenshot & Screen Recording
      await FlutterWindowManagerPlus.addFlags(
          FlutterWindowManagerPlus.FLAG_SECURE);

      // حظر التقاط الصوت
      await _protectionService.blockAudioCapture();

      // بدء مراقبة تطبيقات التسجيل
      await _protectionService.startMonitoring();

      // الاستماع لأي محاولة تسجيل
      _recordingSubscription =
          _protectionService.recordingStateStream.listen((isRecording) {
        if (isRecording) {
          _handleRecordingDetected();
        }
      });
    } catch (e) {
      FirebaseCrashlytics.instance
          .recordError(e, null, reason: 'Protection Init Error');
    }
  }

  // ✅ التعامل مع اكتشاف التسجيل (تم التعديل لإيقاف الصوت)
  void _handleRecordingDetected() {
    if (!mounted) return;

    // حتى إذا تم الكشف مسبقاً، نتأكد من تطبيق الإيقاف مرة أخرى
    setState(() => _isRecordingDetected = true);

    // 🛑 كتم الصوت وإيقاف الفيديو فوراً
    _controller.mute(); // كتم الصوت
    _controller.pause(); // إيقاف الفيديو

    FirebaseCrashlytics.instance.log(
        "🚨 Security: Screen Recording Detected on YouTube Player! Muted & Paused.");
  }

  /// ✅ [RECORDING-RETRY] زر «إعادة المحاولة» في شاشة التنبيه الأمني.
  /// بيعيد فحص حالة التسجيل الفعلية (مكالمة / تسجيل واتساب / تسجيل شاشة)؛
  /// لو خلص يشيل التنبيه ويرجّع الصوت ويكمّل الفيديو من نفس المكان، ولو
  /// لسه شغّال بيفضل التنبيه ظاهر. قبل كده كان التنبيه يفضل للأبد حتى بعد
  /// انتهاء التسجيل (المشغّل كان بيتجاهل إشارة «التسجيل وقف»).
  Future<void> _retryAfterRecording() async {
    if (!mounted || _isCheckingRecording) return;
    setState(() => _isCheckingRecording = true);

    bool stillRecording = true;
    try {
      stillRecording = await _protectionService.checkRecordingStatus();
      // تأخير بسيط عشان المستخدم يشوف الـ spinner ونتجنب سباق مع النداء الدوري.
      await Future.delayed(const Duration(milliseconds: 600));
    } catch (_) {
      stillRecording = true;
    }

    if (!mounted) return;

    if (stillRecording) {
      setState(() => _isCheckingRecording = false);
      return;
    }

    // مهم: نصفّر العلم *قبل* play() عشان _playerListener (الحارس الإضافي)
    // ما يوقف الفيديو تاني فور تشغيله.
    setState(() {
      _isRecordingDetected = false;
      _isCheckingRecording = false;
    });
    FirebaseCrashlytics.instance.log(
        "✅ Security: Recording ended — user retried, YouTube playback resumed.");

    try {
      _controller.unMute();
      _controller.play();
    } catch (e, stack) {
      FirebaseCrashlytics.instance.recordError(e, stack,
          reason: 'Youtube Resume After Recording Retry Error');
    }
  }

  // ✅ إعادة تفعيل الحماية عند العودة للتطبيق
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _trackProgress(force: true);
      _controller.pause();
    } else if (state == AppLifecycleState.resumed) {
      _protectionService.blockAudioCapture();

      // إذا كان هناك تسجيل، نعيد تطبيق الحظر (كتم وإيقاف)
      if (_isRecordingDetected) {
        _controller.mute();
        _controller.pause();
      }
    }
  }

  void _playerListener() {
    _tryApplyResume();
    _trackProgress();

    if (_controller.value.hasError) {
      FirebaseCrashlytics.instance
          .log("Youtube Player Error: ${_controller.value.errorCode}");
    }

    // ✅ حارس إضافي: إذا كان الفيديو يعمل وهناك تسجيل، أوقفه
    if (_isRecordingDetected && _controller.value.isPlaying) {
      _controller.pause();
      _controller.mute();
    }
  }

  /// 💧 يحدد إعداد العلامة المائية (الممرّر ← كاش المادة ← الافتراضي) ونصها.
  Future<void> _initWatermark() async {
    final cfg = await WatermarkRepository.instance.resolve(
      passed: widget.watermark,
      subjectId: widget.subjectId,
    );
    final text = await WatermarkRepository.instance.resolveText(cfg.video.content);
    if (!mounted || _isDisposing) return;
    setState(() {
      _wm = cfg;
      _userIdText = text;
    });
  }

  // ✅ التعديل لحل مشكلة أبعاد الشاشة والرجوع الآمن
  Future<void> _safeExit() async {
    if (_isDisposing) return;

    if (mounted) setState(() => _isDisposing = true);

    try {
      _trackProgress(force: true); // ✅ [RESUME] احفظ الموضع قبل الإيقاف
      _controller.pause();
      
      await WakelockPlus.disable();

      // استعادة وضع النظام الطبيعي مع فرض الوضع الطولي (Portrait)
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual,
          overlays: SystemUiOverlay.values);
      await SystemChrome.setPreferredOrientations([
        DeviceOrientation.portraitUp,
      ]);
      
      // ✅ المهلة الزمنية لكي يتمكن الأندرويد من إعادة رسم الشاشة قبل الخروج
      await Future.delayed(const Duration(milliseconds: 250));
    } catch (e) {
      debugPrint("⚠️ SafeExit Error: $e");
    } finally {
      if (mounted) Navigator.of(context).pop();
    }
  }

  @override
  void deactivate() {
    _controller.pause();
    super.deactivate();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this); // ✅ إزالة المراقب
    _recordingSubscription?.cancel();
    _protectionService.stopMonitoring();
    
    // تأكد من الإغلاق الآمن في حال تم تدمير الـ Widget بشكل غير متوقع
    if (!_isDisposing) {
      WakelockPlus.disable();
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual,
          overlays: SystemUiOverlay.values);
      SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    }

    _trackProgress(force: true); // ✅ [RESUME] احفظ الموضع قبل التدمير
    _controller.removeListener(_playerListener);
    _controller.dispose();

    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // ✅ استخدام PopScope لمنع الرجوع الافتراضي واستخدام _safeExit
    return PopScope(
      canPop: false,
      onPopInvoked: (didPop) async {
        if (didPop) return;
        await _safeExit();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(
          children: [
            // 1. مشغل الفيديو
            Padding(
              // ✅ [TASKBAR-FIX] نرفع المشغّل (وبالتالي شريط التقدم بتاعه)
              // فوق الـ Taskbar بدل ما يتغطّى بيه.
              padding: EdgeInsets.only(bottom: PlayerInsets.systemInsets(context).bottom),
              child: Center(
              // ✅ التعديل لحل مشكلة انهيار اللمس (Null Check Operator)
              child: IgnorePointer(
                ignoring: _isDisposing,
                // ✅ شريط التقدم وأوقات التشغيل تبقى دائماً باتجاه LTR بشكل
                // متعمد، حتى داخل واجهة عربية RTL، حسب الاتفاقية المعتادة
                // لمشغلات الفيديو.
                child: Directionality(
                  textDirection: TextDirection.ltr,
                  child: YoutubePlayer(
                    controller: _controller,
                    showVideoProgressIndicator: true,
                    progressIndicatorColor: AppColors.accentYellow,
                    progressColors: ProgressBarColors(
                      playedColor: AppColors.accentYellow,
                      handleColor: AppColors.accentYellow,
                    ),
                    bottomActions: [
                      const CurrentPosition(),
                      const SizedBox(width: 10),
                      const ProgressBar(isExpanded: true),
                      const SizedBox(width: 10),
                      const RemainingDuration(),
                      const PlaybackSpeedButton(),
                    ],
                  ),
                ),
              ),
            ),
            ),

            // 2. العلامة المائية (إعدادات المدرس)
            if (!_isDisposing)
              VideoWatermarkOverlay(
                config: _wm.video,
                text: _userIdText,
                videoAspectRatio: 16 / 9, // نسبة YoutubePlayer الافتراضية
              ),

            // 3. زر الرجوع والعنوان
            Positioned(
              top: 20,
              left: 20,
              right: 20,
              child: SafeArea(
                child: Row(
                  children: [
                    GestureDetector(
                      onTap: () => _safeExit(), // ✅ استدعاء الرجوع الآمن
                      child: Container(
                        padding: const EdgeInsets.all(8),
                        decoration: const BoxDecoration(
                          color: Colors.black54,
                          shape: BoxShape.circle,
                        ),
                        child: DirectionalFlip(child: Icon(LucideIcons.arrowLeft,
                            color: Colors.white, size: 20)),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: Container(
                        padding:
                            const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(
                          color: Colors.black54,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          widget.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white, fontSize: 12),
                        ),
                      ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Tooltip(
                      message: AppLocalizations.of(context)!.rotateScreen,
                      child: GestureDetector(
                        onTap: () => PlayerOrientations.toggle(context),
                        child: Container(
                          padding: const EdgeInsets.all(8),
                          decoration: const BoxDecoration(
                            color: Colors.black54,
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(Icons.screen_rotation,
                              color: Colors.white, size: 20),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),

            // 4. ✅ شاشة التحذير الحمراء عند اكتشاف التسجيل (فوق كل شيء)
            // ودجت مشتركة: SafeArea + scroll (تشتغل في الوضع الأفقي) +
            // زر إعادة المحاولة + زر الإغلاق.
            if (_isRecordingDetected)
              Positioned.fill(
                child: RecordingAlertOverlay(
                  isChecking: _isCheckingRecording,
                  onRetry: _retryAfterRecording,
                  onClose: () => _safeExit(),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
