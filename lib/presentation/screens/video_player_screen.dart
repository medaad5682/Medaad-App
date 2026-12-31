import 'dart:async';
import 'dart:io' show Platform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show
        HardwareKeyboard,
        KeyEvent,
        KeyRepeatEvent,
        KeyUpEvent,
        PhysicalKeyboardKey;
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../../core/services/crash_reporter.dart'; // 🪟 بديل Crashlytics
import 'package:dio/dio.dart';
// ✅ مكتبات الحماية
import 'package:Medaad/l10n/generated/app_localizations.dart';

import '../../core/constants/app_colors.dart';
import '../../core/constants/api_constants.dart';
import '../../core/services/api_client.dart';
import '../../core/services/app_state.dart';
import '../../core/services/local_video_proxy.dart'; // 🔒 [الجزء 3]
import '../../core/services/hwdec_policy.dart'; // 🎞️ سياسة فك الترميز (hwdec)
import '../../core/services/audio_profile_store.dart'; // 🔊 ذاكرة بروفايل الصوت
import '../../core/services/windows_security/native_security.dart';
import '../../core/services/windows_security/security_log.dart'; // 🩺 [DIAG]
import '../../core/services/windows_security/security_config.dart';
import '../../core/services/windows_security/security_policy.dart';
import '../../core/services/windows_security/security_reporter.dart';
import '../../core/utils/windows_texts.dart';
import '../../core/services/watermark_repository.dart'; // 💧 إعدادات العلامة المائية (الكاش + النص)
import '../../core/services/windows_security/security_monitor.dart'; // 🔒 [الجزء 1]
import '../../data/models/watermark_config.dart';
import '../widgets/watermark/video_watermark_overlay.dart';
import '../../core/services/video_progress_service.dart';
import 'package:Medaad/presentation/widgets/directional_icon.dart';
import 'package:Medaad/presentation/widgets/safe_seek_bar.dart';
import 'package:Medaad/core/utils/player_insets.dart';
import 'package:Medaad/presentation/widgets/playback_speed_sheet.dart';

class VideoPlayerScreen extends StatefulWidget {
  final Map<String, String> streams;
  final String title;
  final String? preReadyAudioUrl;

  /// Lesson/video ID used to re-fetch a fresh signed stream URL from
  /// `/api/secure/get-video-id` when the user retries after a playback
  /// error. Optional so screens that don't have an ID handy (e.g. offline
  /// downloads, or the Explode direct-play path) still work — retry then
  /// simply reuses the original (possibly stale/expired) URLs, same as
  /// before this fix. Mirrors NativeVideoPlayerScreen.lessonId.
  final String? lessonId;

  /// معرّف الدرس المستخدم **فقط** لحفظ/استعادة موضع المشاهدة (انظر
  /// VideoProgressService). منفصل عن [lessonId] عمدًا: [lessonId] بيفعّل
  /// جلب روابط بث جديدة عند إعادة المحاولة، وده مش مطلوب في مسار الـ
  /// Explode. لو null بنستخدم [lessonId].
  final String? progressLessonId;

  /// 💧 إعدادات العلامة المائية من آخر جلب لمحتوى المادة (أونلاين). لو null
  /// (تشغيل أوفلاين مثلاً) نقرأ آخر نسخة محفوظة لـ [subjectId] ثم الافتراضي.
  final WatermarkConfig? watermark;
  final String? subjectId;

  const VideoPlayerScreen({
    super.key,
    required this.streams,
    required this.title,
    this.preReadyAudioUrl,
    this.lessonId,
    this.progressLessonId,
    this.watermark,
    this.subjectId,
  });

  @override
  State<VideoPlayerScreen> createState() => _VideoPlayerScreenState();
}

class _VideoPlayerScreenState extends State<VideoPlayerScreen>
    with WidgetsBindingObserver, TickerProviderStateMixin {
  late final Player _player;
  // ── Fix: "[Player] has been disposed" assertion in NativePlayer.seek/play ──
  // هذه الاشتراكات (error/buffering/position) كانت تُنشأ بـ .listen(...) دون
  // حفظها، أي أنها تبقى فعّالة حتى بعد _player.dispose(). عند مغادرة
  // الشاشة، إن أطلق أي من هذه الـ streams حدثاً أخيراً أثناء stop()/dispose()
  // (وهو أمر شائع لهذه الأنواع من الـ streams)، كان الـ listener يستدعي
  // _player.seek()/play()/pause() على مشغّل تم التخلص منه بالفعل فيرمي هذا
  // الخطأ ويُسقط التطبيق. حفظ الاشتراكات هنا وإلغاؤها أولاً في _safeExit()
  // (قبل stop()/dispose()) يمنع وصول أي حدث متأخر لهذه الاستدعاءات إطلاقاً.
  StreamSubscription? _playerErrorSubscription;
  StreamSubscription? _playerBufferingSubscription;
  StreamSubscription? _playerPositionSubscription;
  StreamSubscription? _playerLogSubscription; // 🩺 [DIAG] mpv logs
  Timer? _loadHeartbeat; // 🩺 [DIAG] حالة المشغّل كل 3 ثواني أثناء التحميل
  int _mpvLogCount = 0; // 🩺 [DIAG]
  late final VideoController _controller;

  // ✅ نسخة قابلة للتعديل من widget.streams. تبدأ بنفس القيم الممرَّرة من
  // الشاشة السابقة، لكن _refreshStreamUrlsIfPossible() (تُستدعى عند إعادة
  // المحاولة بعد خطأ) قد تستبدلها بروابط جديدة موقّعة حديثًا بدل الاعتماد
  // إلى الأبد على نفس الخريطة الأصلية التي قد تحتوي روابط منتهية الصلاحية.
  // نفس الفكرة المطبَّقة في NativeVideoPlayerScreen._streamsMap.
  late Map<String, String> _streamsMap;

  String _currentQuality = "";
  List<String> _sortedQualities = [];
  double _currentSpeed = 1.0;

  bool _isError = false;
  String _errorMessage = "";
  bool _isInitialized = false;
  
  // ✅ متغير لحفظ مكان توقف الفيديو عند انقطاع الشبكة
  Duration _errorPosition = Duration.zero;

  // ✅ [RETRY-SEEK-FIX] آخر موضع تشغيل معروف — يُحدَّث باستمرار من مستمع
  // position أثناء التشغيل الطبيعي. عند وقوع خطأ شبكة، قد يُعيد MediaKit
  // _player.state.position إلى صفر قبل وصول callback الخطأ، لذا نحفظ
  // القيمة هنا بشكل مستقل حتى لا تضيع.
  Duration _lastKnownPosition = Duration.zero;

  bool _isVideoLoading = true;

  // ✅ [QUALITY-SWITCH RESUME FIX] موضع الاستئناف المطلوب بعد فتح مصدر
  // جديد (مثلاً عند تغيير الجودة). لا نستدعي seek() مباشرة بعد open() لأن
  // مصدر الشبكة (خصوصاً قائمة HLS جديدة بالكامل عند تبديل الجودة) لا يملك
  // بعد نطاقاً قابلاً للـ seek عند تلك اللحظة، فتُتجاهل الحركة بصمت.
  // بدلاً من ذلك نخزّن الهدف هنا، وننفذ الـ seek فعلياً داخل مستمع
  // buffering أدناه بمجرد انتهاء التخزين المؤقت وقبل استئناف التشغيل.
  Duration? _pendingResumePosition;
  int _playGeneration = 0; // ✅ [AUTOPLAY-FIX] يميّز كل استدعاء لـ _playVideo

  // 🎞️ [HWDEC] فك ترميز الفيديو: الوضع الحالي (فهرس في HwdecPolicy.modes).
  // بنبدأ بـ auto-safe وننزل تلقائيًا لوضع أكثر توافقًا لو الجهاز بيعاني.
  int _hwdecIdx = HwdecPolicy.autoIndex;
  bool _hwdecSwitching = false;
  int _hwdecErrCount = 0;

  // ✅ [AUTOPLAY-FIX-2] السبب الجذري لمشكلة «الفيديو بيفتح paused»:
  // media_kit بيطلق حدث buffering=false بشكل غير مشروط من جوه stop() — سواء
  // من استدعاء `_player.stop()` الصريح في _playVideo أو من stop() الداخلية
  // اللي open() بتناديها. المستمع كان بيعتبر الحدث ده «المصدر جاهز» ويستدعي
  // play() قبل open() بلحظة، وبعدها open(play: false) بيرجّع pause=yes
  // فيفضل الفيديو واقف و_isVideoLoading بقى false فشبكة الأمان
  // (_ensureAutoPlay) كانت بتخرج من غير ما تعمل حاجة. الحل: المستمع
  // يتجاهل أي حدث قبل ما open() (وربط الصوت) يخلصوا فعلاً.
  bool _sourceOpened = false;
  // 🛠 [STALE-ERROR-FIX] true طول ما بنقفل المصدر القديم (بروكسي + player.stop()).
  // أخطاء tcp/EOF اللي بتطلع في الفترة دي ناتجة عن إقفالنا إحنا للمصدر القديم،
  // مش عن مشكلة شبكة حقيقية — لازم تتجاهل.
  bool _switchingSource = false;
  // 🛠 خطأ tcp عابر وإحنا بنشغّل: مانعرضش شاشة الخطأ فورًا، نستنى نشوف هل mpv
  // اتعافى لوحده (بيعمل reconnect تلقائي)؛ لو لأ نعرض الخطأ.
  Timer? _transientErrorTimer;

  // ✅ [RESUME] حفظ تقدّم المشاهدة: لو الطالب قفل الفيديو ورجع فتحه يكمّل
  // من نفس النقطة. _progressHoldUntil بيمنع الحفظ لحظات قصيرة بعد الـ seek
  // الخاص بالاستئناف عشان أي قيمة position قديمة ما تكتبش فوق التقدّم.
  DateTime? _progressHoldUntil;

  String? get _progressKey {
    final id = widget.progressLessonId ?? widget.lessonId;
    if (id == null || id.isEmpty) return null;
    return VideoProgressService.mediaKitKey(id);
  }

  int _stabilizingCountdown = 0;
  Timer? _countdownTimer;

  bool _isDisposing = false;
  LocalVideoProxy? _videoProxy; // 🔒 [الجزء 3]

  // 🔒 حماية الصوت: التفعيل من لوحة التحكم (exclusive_audio) — بيتحدد وقت تهيئة
  // المشغّل بعد ما إعدادات السيرفر توصل (راجع _initializePlayerScreen).
  bool _exclusiveAudio = false;
  Timer? _audioDeviceTimer;

  // 🩺 [AUDIO-DIAG] تشخيص فشل الصوت الحصري: بيتبعت كامل داخل بلاغ
  // audio_exclusive_failed (اللوج المحلي مقفول عند الطلاب فالبلاغ هو الوسيلة
  // الوحيدة). العدّادات static عشان تفضل عايشة بين شاشات الفيديو في نفس
  // تشغيلة التطبيق — يبان لو الأول اشتغل والباقي فشل.
  static int _audioFailTotal = 0;
  static int _audioOkTotal = 0;
  static String? _audioLastOk;
  static final Map<String, DateTime> _audioLastFailAt = <String, DateTime>{};
  final Stopwatch _screenAge = Stopwatch()..start();
  final List<String> _audioLogRing = <String>[]; // آخر رسائل mpv الخاصة بالصوت
  final List<String> _warnLogRing = <String>[]; // آخر تحذيرات/أخطاء mpv (أي نوع)
  final List<String> _audioDeviceHistory = <String>[]; // تغيّر الجهاز بمرور الوقت
  StreamSubscription<AudioDevice>? _audioDeviceSub;
  StreamSubscription<List<AudioDevice>>? _audioDevicesSub;
  bool _audioFailBusy = false;
  bool _exclusiveFellBack = false; // رجعنا للوضع العادي بعد فشل الحصري

  // 🔊 [UNDERRUN-GUARD] لو WASAPI الحصري بيعمل under-runs متكررة (الصوت بيقطّع
  // والفيديو بيتبع الصوت فبيبان بطيء) ننزل للبروفايل اللي بعده تلقائيًا.
  // القياس من الحالات الفعلية: الجهاز المعطوب كان ~٢٤ تحذير/ثانية من أول
  // ٠٫١ ثانية، والسليم صفر؛ فالعتبة (٤٠ في ٣ ثواني) بعيدة عن الاتنين.
  static const int _kUnderrunBurst = 40;
  static const Duration _kUnderrunWindow = Duration(seconds: 3);
  static const Duration _kProfileStableAfter = Duration(seconds: 10);
  static const int _kUnderrunMaxSwitches = 3;
  // أجهزة/صيغ جرّبنا كل بروفايلاتها وفضلت بتقطّع: ما نعيدش الدوران في كل فيديو.
  static final Set<String> _underrunGaveUp = <String>{};
  final List<DateTime> _underrunTimes = <DateTime>[];
  int _underrunTotal = 0;
  int _underrunSwitches = 0;
  bool _underrunBusy = false;
  Timer? _profileStableTimer;

  /// مفتاح ذاكرة البروفايل: الجهاز + صيغته في ويندوز (لو الصيغة اتغيّرت يتلغي).
  String get _profileStoreKey => '$_exclusiveDeviceKey|$_nativeFmtDesc';

  // 🔊 [EXCLUSIVE-PROFILES] بروفايلات فتح الصوت الحصري، بالترتيب.
  //
  // السلسلة (كل خطوة هي احتياطي اللي قبلها):
  //  0) [native] الـ Default Format الحقيقي للجهاز، مقروء من ويندوز
  //     (PKEY_AudioEngine_DeviceFormat) — مفيش تخمين. بتتضاف *بس* لو القراءة
  //     نجحت والصيغة مفهومة لـ mpv.
  //  1) السلوك الأصلي (mpv يتفاوض مع الجهاز لوحده: auto-safe).
  //  2) stereo + صيغة/معدل تلقائيين.
  //  3) stereo s16 48000   4) stereo s16 44100  (تخمينات ثابتة).
  //  5) لو الكل فشل: التقرير + (الوضع المشترك أو الحجب حسب
  //     exclusive_audio_required من لوحة التحكم).
  // لو قراءة الصيغة فشلت أو مش مدعومة، القايمة بتبقى بالظبط القايمة القديمة.
  static const Map<String, String> _autoProfile = <String, String>{
    'audio-channels': 'auto-safe',
    'audio-format': 'no',
    'audio-samplerate': '0',
  };
  static const List<Map<String, String>> _staticProfiles =
      <Map<String, String>>[
    _autoProfile,
    {'audio-channels': 'stereo', 'audio-format': 'no', 'audio-samplerate': '0'},
    {'audio-channels': 'stereo', 'audio-format': 's16', 'audio-samplerate': '48000'},
    {'audio-channels': 'stereo', 'audio-format': 's16', 'audio-samplerate': '44100'},
  ];
  // القايمة الفعلية لهذه الشاشة (native أولًا لو اتقرا + الثابتة بدون تكرار).
  List<Map<String, String>> _exclusiveProfiles = _staticProfiles;
  String _nativeFmtDesc = 'not-read'; // للتشخيص فقط
  static String _profileSig(Map<String, String> p) =>
      '${p['audio-channels']}|${p['audio-format']}|${p['audio-samplerate']}';
  // البروفايل اللي نجح لكل جهاز (static: بيفضل طول تشغيلة التطبيق، فالفيديو
  // التاني على نفس الجهاز مايعيدش المحاولات الفاشلة). بنخزّن "بصمة" البروفايل
  // مش رقمه، لأن ترتيب القايمة ممكن يتغيّر لو صيغة الجهاز اتغيّرت.
  static final Map<String, String> _exclusiveProfileByDevice =
      <String, String>{};
  int _exclusiveProfileIdx = 0;
  String _exclusiveDeviceKey = '';

  // 🔊 [SHARED-SPECS] الوضع المشترك بيفتح device buffer حجمه 50ms (2400 عينة
  // @48kHz)، والحصري بياخد الـ period الافتراضي للدرايفر (10ms على Realtek):
  // أي تأخير في تغذية الصوت أكتر من 10ms = Under-run. الخيار
  // `wasapi-exclusive-buffer` (mpv 0.39+) بيطلب buffer أكبر للحصري. على libmpv
  // أقدم الخيار مش موجود: بنسجّل النتيجة ونكمّل بالسلوك القديم من غير كسر.
  static const int _kExclusiveBufferUs = 50000;
  static bool _exclBufProbeReported = false; // بلاغ واحد في تشغيلة التطبيق
  static String _exclBufState = 'not-tried';
  static String _mpvVersion = 'unknown';
  // 🔊 [BUF-FALLBACK] أجهزة الصوت اللي فتح الصوت الحصري فشل معاها بالـ buffer
  // الكبير في التشغيلة دي: الشاشات اللي بعد كده بتبدأ بالـ buffer الافتراضي
  // مباشرة (من غير محاولة فاشلة تانية). في الذاكرة بس: مع إعادة تشغيل التطبيق
  // بنجرّب الـ buffer الكبير من جديد.
  static final Set<String> _exclBufRejectedDevices = <String>{};
  bool _exclBufApplied = false; // الـ buffer الكبير مطبّق فعليًا على الـ player ده
  bool _exclBufFallbackTried = false; // محاولة الرجوع للافتراضي اتعملت مرة
  // محاولة الـ buffer الافتراضي لسه ماتأكدش نجاحها (بتتصفّر لما الصوت يفتح).
  bool _exclBufDefaultTrialPending = false;
  // 🔊 [DEFAULT-PASS] لفّة تانية بالـ buffer الافتراضي على باقي البروفايلات
  // بتبدأ مرة واحدة بس بعد ما كل البروفايلات بالـ buffer الكبير تفشل.
  bool _exclBufDefaultPassStarted = false;
  // 🔊 [BUF-SAVE] نتيجة الـ buffer اللي نجحت قبل كده لجهاز الصوت ده ('50000' أو
  // 'default')، بتتحفظ بعد ما الصوت يثبت [_kProfileStableAfter] من غير مشاكل،
  // وبتتطبّق مباشرة في المرات الجاية. في الذاكرة + على الديسك (نفس مخزن
  // البروفايلات، بمفتاح `<الجهاز|الصيغة>#buf`).
  static final Map<String, String> _exclBufByDevice = <String, String>{};
  String? _savedBufMode;
  String get _bufStoreKey => '$_profileStoreKey#buf';
  DateTime _lastProfileSwitch = DateTime.fromMillisecondsSinceEpoch(0);
  bool _profileOkReported = false;
  bool _sharedFailReported = false;
  bool _fallbackOkReported = false;
  bool _dbgHasExtAudio = false;
  DateTime? _dbgOpenAt;

  // 💧 العلامة المائية: الإعداد (من المدرس) + النص (phone/username/both)
  WatermarkConfig _wm = WatermarkConfig.defaults;
  String _watermarkText = "";

  Timer? _seekDebounceTimer;
  Duration _accumulatedSeekAmount = Duration.zero;

  // ✅ [SEEK-LOCK] Replaces the AV-sync watchdog.
  // Every intentional seek increments this counter; the position listener
  // ignores transient backward jumps while it is > 0.
  int _seekLockCount = 0;
  Timer? _seekLockReleaseTimer;

  // ✅ [DOUBLE-TAP SEEK] متغيرات النقر المزدوج للتقديم/الرجوع
  int _leftTapCount = 0;
  int _rightTapCount = 0;
  Timer? _leftTapTimer;
  Timer? _rightTapTimer;
  bool _showLeftTapOverlay = false;
  bool _showRightTapOverlay = false;

  // ✅ [LONG-PRESS SPEED] متغيرات الضغط المطوّل لتسريع ×2
  bool _isLongPressActive = false;

  // ⌨️ [KEYBOARD-SHORTCUTS] متغيرات اختصارات الكيبورد (على طريقة يوتيوب)
  // Space: ضغطة قصيرة = تشغيل/إيقاف، ضغط مطوّل (≥ 500ms) = ×2 لحد ما يتسيب.
  static const Duration _spaceHoldThreshold = Duration(milliseconds: 500);
  static const double _speedKeyStep = 0.25; // Shift+< / Shift+>
  static const double _volumeKeyStep = 5.0; // ↑ / ↓
  bool _spaceKeyDown = false;
  bool _spaceHoldActive = false;
  Timer? _spaceHoldTimer;
  // مستوى صوت المشغّل (0–100). بنحتفظ بنسخة محلية لأن _player.state.volume
  // بيتحدّث بعد وقت، فالضغط المتكرر على ↑/↓ كان هيقرا قيمة قديمة.
  double _volume = 100.0;
  double _volumeBeforeMute = 100.0;
  // مؤشر صغير (OSD) بيظهر لحظة مع كل اختصار. ValueNotifier عشان ما نعملش
  // setState لشاشة الفيديو كلها مع كل ضغطة.
  final ValueNotifier<_PlayerOsd?> _osd = ValueNotifier<_PlayerOsd?>(null);
  Timer? _osdTimer;

  // الأرقام 0–9 (الصف العلوي + لوحة الأرقام). بنستخدم PhysicalKey عشان تشتغل
  // مع أي لغة كيبورد (عربي/إنجليزي).
  static final Map<PhysicalKeyboardKey, int> _digitKeys = {
    PhysicalKeyboardKey.digit0: 0,
    PhysicalKeyboardKey.digit1: 1,
    PhysicalKeyboardKey.digit2: 2,
    PhysicalKeyboardKey.digit3: 3,
    PhysicalKeyboardKey.digit4: 4,
    PhysicalKeyboardKey.digit5: 5,
    PhysicalKeyboardKey.digit6: 6,
    PhysicalKeyboardKey.digit7: 7,
    PhysicalKeyboardKey.digit8: 8,
    PhysicalKeyboardKey.digit9: 9,
    PhysicalKeyboardKey.numpad0: 0,
    PhysicalKeyboardKey.numpad1: 1,
    PhysicalKeyboardKey.numpad2: 2,
    PhysicalKeyboardKey.numpad3: 3,
    PhysicalKeyboardKey.numpad4: 4,
    PhysicalKeyboardKey.numpad5: 5,
    PhysicalKeyboardKey.numpad6: 6,
    PhysicalKeyboardKey.numpad7: 7,
    PhysicalKeyboardKey.numpad8: 8,
    PhysicalKeyboardKey.numpad9: 9,
  };

  // ✅ [TAP-INTERCEPT] مؤقت لاكتشاف ما إذا كانت النقرة جزءاً من نقر مزدوج
  Timer? _leftTapInhibitTimer;
  Timer? _rightTapInhibitTimer;
  int _leftRawTapCount = 0;
  int _rightRawTapCount = 0;

  // ✅ [RIPPLE ANIMATION] متحكمات الأنيميشن للدوائر المتموجة
  late AnimationController _leftRippleController;
  late AnimationController _rightRippleController;
  late Animation<double> _leftRippleAnim;
  late Animation<double> _rightRippleAnim;

  final Map<String, String> _serverHeaders = {
    'User-Agent': 'ExoPlayerLib/2.18.1 (Linux; Android 12)',
  };
  final Map<String, String> _youtubeHeaders = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 🔒 [الجزء 1] لو الحظر الأمني اشتغل، لازم المشغّل يقف فعليًا مش بس
    // تتغطى الشاشة (الـ overlay لوحده كان بيسيب الفيديو شغال تحته).
    SecurityMonitor.instance.blocked.addListener(_onSecurityBlockChanged);
    // ⌨️ [KEYBOARD-SHORTCUTS] معالج كيبورد عام (مش مربوط بـ Focus) عشان يفضل
    // شغّال حتى لو التركيز راح لأي ودجت جوه الشاشة. بيتشال في dispose().
    HardwareKeyboard.instance.addHandler(_handleHardwareKey);
    // ملحوظة: ملء الشاشة الإجباري ومراقبة فقد التركيز بقوا على مستوى
    // التطبيق كله، مش هنا تحديدًا — راجع main.dart و
    // core/services/windows_security/focus_guard.dart.

    // ✅ [RIPPLE] تهيئة متحكمات أنيميشن الدوائر المتموجة
    _leftRippleController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 400),
    );
    _rightRippleController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 400),
    );
    _leftRippleAnim = CurvedAnimation(
      parent: _leftRippleController,
      curve: Curves.easeOut,
    );
    _rightRippleAnim = CurvedAnimation(
      parent: _rightRippleController,
      curve: Curves.easeOut,
    );

    _initializePlayerScreen();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _saveProgressNow();
      _player.pause();
    }
  }

  /// 🔒 [الجزء 1] بيتنادى كل ما حالة SecurityMonitor.blocked تتغير. لما تبقى
  /// مش null (VM / debugger / Frida / فقد حماية التسجيل) بنحفظ موضع التشغيل
  /// ونوقف المشغّل. كله داخل try/catch لأن `_player` ممكن لسه ما اتهيّأش.
  void _onSecurityBlockChanged() {
    if (SecurityMonitor.instance.blocked.value == null) return;
    if (_isDisposing) return;
    try {
      _saveProgressNow();
    } catch (_) {}
    try {
      // الاتنين Futures مش بنستناهم هنا، فبنبلع أي خطأ متأخر منهم.
      _player.pause().catchError((_) {});
      _player.stop().catchError((_) {});
    } catch (_) {}
  }

  Future<void> _initializePlayerScreen() async {
    _streamsMap = Map<String, String>.from(widget.streams);

    CrashReporter.instance
        .log("🎬 MediaKit: Optimized Init for '${widget.title}'");
    await CrashReporter.instance
        .setCustomKey('video_title', widget.title);

    try {
      await WakelockPlus.enable();

      _player = Player(
        configuration: PlayerConfiguration(
          bufferSize: 16 * 1024 * 1024,
          vo: 'gpu',
          // 🩺 verbose بس في النسخ التشخيصية (STARTUP_LOG). 'info' كافي لحارس
          // الـ under-runs (warn) وكشف فتح الصوت (سطر AO:) من غير تكلفة اللوج التفصيلي.
          logLevel:
              SecurityPolicy.verboseLog ? MPVLogLevel.v : MPVLogLevel.info,
        ),
      );
      _playerLogSubscription = _player.stream.log.listen(_onMpvLog); // 🩺 [DIAG]
      _attachAudioDiagnostics(); // 🩺 [AUDIO-DIAG]

      // 🎞️ [HWDEC] الوضع المحفوظ لهذا الجهاز (الافتراضي auto-safe). بدل 'auto'
      // اللي بيجرّب أي decoder حتى غير الموثوق (سبب شاشة سودا/تهنيج على بعض
      // الدرايفرات)، auto-safe بيستخدم الـ decoders الموثوقة بس، ولو فشل mpv
      // بينزل للفك البرمجي لوحده.
      _hwdecIdx = await HwdecPolicy.loadIndex();
      await _setHwdec(HwdecPolicy.modes[_hwdecIdx]);
      SecurityLog.write('player', 'hwdec mode=${HwdecPolicy.modes[_hwdecIdx]}');
      await (_player.platform as dynamic).setProperty('video-sync', 'audio');
      await (_player.platform as dynamic).setProperty('framedrop', 'vo');

      await (_player.platform as dynamic)
          .setProperty('cache-pause-wait', '3');

      // 🔒 WASAPI فقط (من غير بدائل): أي بديل تلقائي بيكون وضع مشترك قابل للتسجيل.
      await SecurityConfig.instance.ready;
      _exclusiveAudio = SecurityConfig.instance.enabled('exclusive_audio');
      if (_exclusiveAudio) {
        await (_player.platform as dynamic).setProperty('ao', 'wasapi');
        await (_player.platform as dynamic)
            .setProperty('audio-exclusive', 'yes');
        try {
          _exclusiveDeviceKey =
              (await NativeSecurity.defaultAudioOutput())?.toLowerCase() ?? '';
        } catch (_) {}
        // 🔊 لو الجهاز ده اتعرف قبل كده إن بروفايل معيّن هو اللي بيشتغل معاه
        // نبدأ بيه؛ غير كده نبدأ بالبروفايل 0 (السلوك الأصلي من غير أي فرض).
        _exclusiveProfiles = await _buildExclusiveProfiles();
        final savedSig = _exclusiveProfileByDevice[_profileStoreKey] ??
            await AudioProfileStore.get(_profileStoreKey);
        final savedIdx = savedSig == null
            ? -1
            : _exclusiveProfiles.indexWhere((p) => _profileSig(p) == savedSig);
        _exclusiveProfileIdx = savedIdx >= 0 ? savedIdx : 0;
        // 🔊 [BUF-SAVE] الـ buffer اللي نجح قبل كده لنفس الجهاز/الصيغة (لو موجود).
        final savedBuf = _exclBufByDevice[_bufStoreKey] ??
            await AudioProfileStore.get(_bufStoreKey);
        _savedBufMode =
            (savedBuf == '$_kExclusiveBufferUs' || savedBuf == 'default')
                ? savedBuf
                : null;
        await _applyExclusiveBuffer(); // 🔊 [SHARED-SPECS]
        await _applyExclusiveProfile(_exclusiveProfileIdx);
      }
      if (mounted) {
        _audioDeviceTimer = Timer.periodic(const Duration(seconds: 5), (_) {
          if (!_isError && !_isDisposing) unawaited(_checkAudioDevice());
          if (!_isDisposing) unawaited(_sampleOsAudioDevice()); // 🩺 [AUDIO-DIAG]
        });
      }

      _controller = VideoController(
        _player,
        configuration: VideoControllerConfiguration(
          hwdec: HwdecPolicy.modes[_hwdecIdx],
        ),
      );

      _playerErrorSubscription = _player.stream.error.listen((error) {
        final errorString = error.toString().toLowerCase();
        SecurityLog.write('player',
            'ERROR event: ${LocalVideoProxy.scrub(error.toString())} (isVideoLoading=$_isVideoLoading sourceOpened=$_sourceOpened)'); // 🩺 [DIAG]

        if (errorString.contains('could not open/initialize audio')) {
          unawaited(_onAudioOutputFailed(LocalVideoProxy.scrub(error.toString())));
          return;
        }

        // ✅ [CONSOLE-CLEANUP] Errors that are expected/transient on real
        // mobile networks (dropped wifi, weak signal, DNS blips, CDN
        // hiccups). These are handled gracefully in the UI below, so they
        // are NOT real crashes — logging them via recordError() just fills
        // the Crashlytics console with noise and can bury genuine bugs.
        final isTransientNetworkError = errorString.contains('tcp') ||
            errorString.contains('timeout') ||
            errorString.contains('ffurl_read') ||
            errorString.contains('resolve hostname') ||
            errorString.contains('route to host') ||
            errorString.contains('handshake') ||
            errorString.contains('connection terminated') ||
            errorString.contains('decoding audio');

        final isExpectedNonError = errorString.contains('failed to open');

        if (isTransientNetworkError) {
          // 🛠 [STALE-ERROR-FIX] خطأ جاي من المصدر القديم اللي لسه بنقفله
          // (إعادة محاولة / تغيير جودة) → تجاهله بدل ما يظهر "مشكلة شبكة" تاني.
          if (_switchingSource || !mounted || _isDisposing) {
            SecurityLog.write('player',
                'ignored stale transient error during source switch');
            return;
          }
          // 🛠 [TRANSIENT-FIX] mpv بيعمل reconnect لوحده، فمانعرضش الخطأ إلا
          // لو عدّت 15 ثانية من غير أي تقدم (لا تشغيل ولا تحميل).
          // لو فيه مراقبة شغالة بالفعل مانبدأهاش من الأول مع كل خطأ جديد.
          if (!(_transientErrorTimer?.isActive ?? false)) {
            final int errGen = _playGeneration;
            final Duration posAtError = _player.state.position;
            final int bytesAtError = _videoProxy?.bytesServed ?? 0;
            int ticks = 0;
            _transientErrorTimer =
                Timer.periodic(const Duration(seconds: 3), (timer) {
              if (!mounted ||
                  _isDisposing ||
                  _isError ||
                  errGen != _playGeneration) {
                timer.cancel();
                return;
              }
              final st = _player.state;
              final progressed = st.position >
                      posAtError + const Duration(milliseconds: 800) ||
                  (_videoProxy?.bytesServed ?? 0) > bytesAtError ||
                  (!st.playing && !st.buffering && !_isVideoLoading);
              if (progressed) {
                timer.cancel();
                SecurityLog.write('player',
                    'transient error self-recovered -> no error UI');
                return;
              }
              if (++ticks < 5) return; // 5 × 3 = 15 ثانية
              timer.cancel();
              // ✅ [RETRY-SEEK-FIX] نستخدم _lastKnownPosition لأن MediaKit قد
              // يُصفّر الموضع الداخلي عند انقطاع الشبكة.
              setState(() {
                _isError = true;
                _errorPosition = _lastKnownPosition;
                _errorMessage = AppLocalizations.of(context)!
                    .networkConnectionProblemMessage;
                _isVideoLoading = false;
              });
              _player.pause();
            });
          }
          // Breadcrumb only — shows up attached to any *later* fatal event
          // for context, but doesn't create its own console entry.
          CrashReporter.instance
              .log('ℹ️ Transient network/stream error (handled): $error');
          return;
        }

        if (isExpectedNonError) {
          CrashReporter.instance
              .log('ℹ️ Media "failed to open" (expected, handled): $error');
          // 🎬 [FIX] لو المصدر فشل يتفتح والشاشة لسه في التحميل → كان بيفضل
          // الـ spinner لف للأبد. دلوقتي بنعرض رسالة خطأ + زر إعادة المحاولة.
          // (_sourceOpened بيمنع أخطاء المصدر القديم أثناء تبديل الجودة.)
          if (mounted && !_isDisposing && _isVideoLoading && _sourceOpened) {
            SecurityLog.write('player',
                'failed-to-open while loading -> showing error UI (was infinite spinner)');
            setState(() {
              _isError = true;
              _errorPosition = _lastKnownPosition;
              _errorMessage = AppLocalizations.of(context)!.videoLoadFailedMessage;
              _isVideoLoading = false;
            });
          }
          return;
        }

        // Anything else is a genuinely unexpected player error — worth
        // keeping in Crashlytics so it's actually visible.
        CrashReporter.instance
            .recordError(error, null, reason: 'MediaKit Stream Error', fatal: false);
      });

      _playerBufferingSubscription = _player.stream.buffering.listen((buffering) {
        if (!buffering && _isVideoLoading && _sourceOpened) {
          unawaited(_onSourceReady());
        }
      });

      _playerPositionSubscription = _player.stream.position.listen((pos) {
        // ✅ [RETRY-SEEK-FIX] نحفظ آخر موضع حقيقي هنا باستمرار.
        // عند وقوع خطأ شبكة قد يُصفَّر _player.state.position قبل
        // وصول callback الخطأ، فنستخدم هذه القيمة بدلاً منه.
        if (pos > Duration.zero && !_isError) {
          _lastKnownPosition = pos;
          _trackProgress(pos);
        }
      });

      _initWatermark();

      if (mounted) {
        setState(() => _isInitialized = true);
        _parseQualities();
      }
    } catch (e, stack) {
      CrashReporter.instance
          .recordError(e, stack, reason: "Initialization Failed");
      if (mounted) {
        setState(() {
          _isError = true;
          _errorMessage = AppLocalizations.of(context)!.playerInitFailedMessage(e.toString());
          _isVideoLoading = false;
        });
      }
    }
  }

  /// ✅ [AUTOPLAY-FIX] المصدر بقى جاهز: نطبّق موضع الاستئناف (لو موجود) ثم
  /// نبدأ التشغيل. اتفصلت عن مستمع buffering عشان تتنادى من أكتر من مكان
  /// (المستمع + _ensureAutoPlay) — آمنة للتكرار لأن أول سطر بيخرج لو
  /// _isVideoLoading خلص بالفعل. وكمان بنستنى الـ seek يخلص قبل play()
  /// عشان الـ seek ما يسيبش المشغّل واقف.
  // ───────────────────────── 🩺 [DIAG] أدوات التشخيص ─────────────────────────
  static final RegExp _mpvKeep = RegExp(
      r'tls|ssl|http|hls|playlist|opening|failed|cannot|could not|timeout|connect|ffmpeg|lavf|demux|wasapi|audio|stream',
      caseSensitive: false);

  void _onMpvLog(PlayerLog l) {
    _captureMpvAudioLog(l); // 🩺 [AUDIO-DIAG] بيشتغل حتى لو اللوج المحلي مقفول
    _watchHwdecErrors(l); // 🎞️ [HWDEC]
    try {
      final isProblem =
          l.level == 'error' || l.level == 'fatal' || l.level == 'warn';
      if (!isProblem) {
        if (_mpvLogCount >= 300) return;
        if (!_mpvKeep.hasMatch('${l.prefix} ${l.text}')) return;
      }
      if (l.level == 'warn' &&
          l.text.startsWith('Under-run') &&
          _underrunTotal > 20) {
        return; // أول ٢٠ سطر كفاية للتشخيص
      }
      _mpvLogCount++;
      var text = LocalVideoProxy.scrub(l.text.trim().replaceAll('\n', ' '));
      if (text.length > 400) text = '${text.substring(0, 400)}…';
      SecurityLog.write('mpv', '[${l.level}] ${l.prefix}: $text');
    } catch (_) {}
  }

  void _startLoadHeartbeat(int gen) {
    _loadHeartbeat?.cancel();
    final sw = Stopwatch()..start();
    _loadHeartbeat = Timer.periodic(const Duration(seconds: 3), (t) {
      if (!mounted ||
          _isDisposing ||
          gen != _playGeneration ||
          !_isVideoLoading) {
        t.cancel();
        return;
      }
      if (sw.elapsed > const Duration(seconds: 90)) {
        SecurityLog.write('player',
            'gen=$gen STILL LOADING after 90s -> heartbeat stopped');
        t.cancel();
        return;
      }
      try {
        final st = _player.state;
        SecurityLog.write(
            'player',
            'gen=$gen loading ${sw.elapsed.inSeconds}s: buffering=${st.buffering} '
            'duration=${st.duration.inSeconds}s position=${st.position.inSeconds}s '
            'buffer=${st.buffer.inSeconds}s playing=${st.playing} '
            'size=${st.width}x${st.height} sourceOpened=$_sourceOpened '
            'isError=$_isError');
      } catch (e) {
        SecurityLog.write('player', 'heartbeat read failed: $e');
      }
    });
  }
  // ───────────────────────────────────────────────────────────────────────────

  Future<void> _onSourceReady() async {
    if (!_isVideoLoading) return;
    SecurityLog.write('player', 'source READY (spinner off) position=${_player.state.position.inSeconds}s duration=${_player.state.duration.inSeconds}s');
    if (!mounted || _isDisposing) return;

    setState(() => _isVideoLoading = false);


    // ✅ [QUALITY-SWITCH RESUME FIX] الآن — وليس فور open() — أصبح للمصدر
    // نطاق قابل للـ seek فعلياً، لذا ننفذ موضع الاستئناف المخزّن هنا قبل
    // استئناف التشغيل أو بدء العد التنازلي.
    final resumeAt = _pendingResumePosition;
    _pendingResumePosition = null;
    if (resumeAt != null && resumeAt != Duration.zero) {
      _acquireSeekLock(const Duration(seconds: 2));
      _progressHoldUntil = DateTime.now().add(const Duration(seconds: 3));
      try {
        await _player.seek(resumeAt);
      } catch (_) {}
      if (!mounted || _isDisposing) return;
    }


{
      // ✅ [AUTOPLAY-FIX-2] تشغيل فوري (أونلاين وأوفلاين) + ضمان إن التشغيل
      // بدأ فعلاً.
      try {
        await _player.play();
      } catch (_) {}
      unawaited(_guaranteePlayback(_playGeneration));
      unawaited(_hwdecWatchdog(_playGeneration)); // 🎞️ [HWDEC]
    }
  }

  // ───────────────────── 🎞️ [HWDEC] فك ترميز متوافق مع معظم الأجهزة ─────────────────────
  Future<void> _setHwdec(String mode) async {
    try {
      await (_player.platform as dynamic).setProperty('hwdec', mode);
    } catch (e) {
      SecurityLog.write('player', 'setProperty(hwdec=$mode) failed: $e');
    }
  }

  /// بيبدّل وضع الفك ويعيد فتح نفس الفيديو من نفس الموضع (mpv بيطبّق الـ hwdec
  /// وقت فتح المصدر). بيتنادى من النزول التلقائي ومن اختيار المستخدم.
  Future<void> _switchHwdec(int idx, {required bool announce}) async {
    if (!mounted || _isDisposing || _hwdecSwitching) return;
    if (idx == _hwdecIdx || idx < 0 || idx >= HwdecPolicy.modes.length) return;
    _hwdecSwitching = true;
    try {
      _hwdecIdx = idx;
      await HwdecPolicy.saveIndex(idx);
      await _setHwdec(HwdecPolicy.modes[idx]);
      SecurityLog.write('player', 'hwdec switched -> ${HwdecPolicy.modes[idx]}');
      if (announce && mounted) {
        _showOsd(LucideIcons.cpu, WindowsTexts.hwdecSwitched(context));
      }
      final url = _streamsMap[_currentQuality];
      if (url != null && mounted && !_isDisposing) {
        final cur = _player.state.position;
        await _playVideo(url,
            startAt: cur > Duration.zero ? cur : _lastKnownPosition);
      }
    } finally {
      _hwdecSwitching = false;
    }
  }

  /// نزول درجة واحدة نحو وضع أكثر توافقًا (تلقائي → نسخ للرام → برمجي).
  Future<void> _downgradeHwdec(String reason) async {
    if (_hwdecIdx >= HwdecPolicy.softwareIndex) return;
    SecurityLog.write('player', 'hwdec downgrade requested: $reason');
    await _switchHwdec(_hwdecIdx + 1, announce: true);
  }

  /// أخطاء الـ hardware decoder في لوج mpv: لو اتكررت 3 مرات في نفس المصدر
  /// ننزل للوضع الأكثر توافقًا.
  void _watchHwdecErrors(PlayerLog l) {
    if (_hwdecIdx >= HwdecPolicy.softwareIndex || _hwdecSwitching) return;
    if (l.level != 'error' && l.level != 'fatal') return;
    final t = '${l.prefix} ${l.text}'.toLowerCase();
    if (!(t.contains('d3d11va') ||
        t.contains('dxva') ||
        t.contains('hwaccel') ||
        t.contains('hwdec'))) {
      return;
    }
    if (++_hwdecErrCount >= 3) {
      _hwdecErrCount = 0;
      unawaited(_downgradeHwdec('mpv hw-decoder errors'));
    }
  }

  /// بعد ما التشغيل يستقر بنقيس الفريمات الساقطة: لو جهاز بيفك بالكارت
  /// (auto-safe) وعمّال يوقّع فريمات بكثرة رغم إن التشغيل بسرعة 1x ومفيش
  /// buffering، يبقى الدرايفر مش مناسب → ننزل لوضع النسخ للرام.
  /// (مابنحكمش لو المستخدم عمل pause/seek/غيّر السرعة أثناء القياس.)
  Future<void> _hwdecWatchdog(int gen) async {
    if (_hwdecIdx != HwdecPolicy.autoIndex) return;

    bool alive() =>
        mounted &&
        !_isDisposing &&
        !_isError &&
        !_hwdecSwitching &&
        gen == _playGeneration;

    Future<int> drops() async {
      var total = 0;
      for (final name in const ['decoder-frame-drop-count', 'frame-drop-count']) {
        try {
          final v = await (_player.platform as dynamic)
              .getProperty(name)
              .timeout(const Duration(milliseconds: 700));
          total += int.tryParse(v?.toString() ?? '') ?? 0;
        } catch (_) {}
      }
      return total;
    }

    bool steady() {
      final st = _player.state;
      return st.playing &&
          !st.buffering &&
          _currentSpeed == 1.0 &&
          !_isLongPressActive;
    }

    // وقت تهدية بعد بدء التشغيل (أول فريمات/seek بتوقّع شوية طبيعي).
    await Future.delayed(const Duration(seconds: 4));
    if (!alive() || !steady()) return;
    final posA = _player.state.position;
    final dropsA = await drops();

    await Future.delayed(const Duration(seconds: 8));
    if (!alive() || !steady()) return;
    final played = _player.state.position - posA;
    if (played < const Duration(seconds: 6) ||
        played > const Duration(seconds: 10)) {
      return; // حصل seek/تقطيع أثناء القياس → قياس غير موثوق.
    }
    final dropped = await drops() - dropsA;
    SecurityLog.write('player',
        'hwdec watchdog: dropped=$dropped frames in ${played.inSeconds}s');
    // أكتر من ~5 فريمات/ثانية ساقطة = تقطيع واضح.
    if (dropped > 40 && alive()) {
      unawaited(_downgradeHwdec('frame drops=$dropped'));
    }
  }

  /// قايمة اختيار وضع فك الترميز يدويًا (من الإعدادات).
  void _showHwdecSelection() {
    if (!mounted) return;
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF1E1E1E),
      builder: (ctx) => PlayerSafeArea(
        child: ListView(
          shrinkWrap: true,
          children: List<Widget>.generate(HwdecPolicy.modes.length, (i) {
            final selected = i == _hwdecIdx;
            return ListTile(
              title: Text(WindowsTexts.hwdecModeLabel(ctx, i),
                  style: TextStyle(
                      color:
                          selected ? AppColors.accentYellow : Colors.white)),
              subtitle: Text(WindowsTexts.hwdecModeHint(ctx, i),
                  style: const TextStyle(color: Colors.white54, fontSize: 12)),
              trailing: selected
                  ? Icon(LucideIcons.check, color: AppColors.accentYellow)
                  : null,
              onTap: () {
                Navigator.pop(ctx);
                unawaited(_switchHwdec(i, announce: false));
              },
            );
          }),
        ),
      ),
    );
  }
  // ───────────────────────────────────────────────────────────────────────────

  /// ✅ [AUTOPLAY-FIX-2] ضمان إن الفيديو اشتغل فعلاً بعد play(). لو لأي سبب
  /// (سباق داخل mpv، أو play() اتبلعت أثناء تجهيز المصدر) المشغّل لسه
  /// paused، نعيد play() كل نص ثانية لحد ~10 ثواني. أول ما نشوف
  /// state.playing == true نخرج فوراً، فمفيش أي تعارض مع ضغطة pause من
  /// المستخدم بعد كده. بتتلغي لو اتفتح مصدر جديد أو حصل خطأ/تسجيل.
  Future<void> _guaranteePlayback(int gen) async {
    for (int i = 0; i < 20; i++) {
      await Future.delayed(const Duration(milliseconds: 500));
      if (!mounted ||
          _isDisposing ||
          _isError ||
          gen != _playGeneration) {
        return;
      }
      try {
        if (_player.state.playing) return;
        debugPrint('▶️ Autoplay guarantee: player still paused, retrying play()');
        await _player.play();
      } catch (_) {}
    }
  }

  /// ✅ [AUTOPLAY-FIX] شبكة أمان: التشغيل التلقائي كان معتمد على حدث
  /// buffering=false وحده، وبعد إضافة الاستئناف (خيار `start` في mpv)
  /// الحدث ده ساعات مبيجيش فالفيديو يفضل paused. هنا بنراقب بعد open():
  /// لو المصدر اتحمّل (duration معروفة ومفيش buffering) و_isVideoLoading
  /// لسه true، نكمّل نفس مسار التشغيل بنفسنا. [gen] بيلغي المراقبة لو
  /// اتفتح مصدر جديد (تغيير جودة / إعادة محاولة).
  Future<void> _ensureAutoPlay(int gen) async {
    final deadline = DateTime.now().add(const Duration(seconds: 15));
    while (DateTime.now().isBefore(deadline)) {
      await Future.delayed(const Duration(milliseconds: 400));
      if (!mounted || _isDisposing || _isError || gen != _playGeneration) {
        return;
      }
      if (!_isVideoLoading) return; // المستمع اشتغل عادي
      try {
        final st = _player.state;
        if (!st.buffering && st.duration > Duration.zero) {
          debugPrint('▶️ Autoplay fallback: buffering event never arrived');
          unawaited(_onSourceReady());
          return;
        }
      } catch (_) {}
    }
  }

  /// ✅ [RESUME] هل مسموح نحفظ التقدّم دلوقتي؟ لا أثناء التحميل/قبل تطبيق
  /// موضع الاستئناف/خلال فترة الـ hold بعد الـ seek.
  bool get _canSaveProgress {
    if (_isVideoLoading || _pendingResumePosition != null) return false;
    final hold = _progressHoldUntil;
    if (hold != null && DateTime.now().isBefore(hold)) return false;
    return true;
  }

  void _trackProgress(Duration pos) {
    if (!_canSaveProgress) return;
    try {
      VideoProgressService.instance
          .update(_progressKey, pos, _player.state.duration);
    } catch (_) {}
  }

  /// حفظ فوري (عند الخروج من المشغّل / دخول التطبيق للخلفية).
  void _saveProgressNow() {
    if (!_canSaveProgress) return;
    try {
      final state = _player.state;
      Duration pos = state.position;
      if (_isError || pos <= Duration.zero) pos = _lastKnownPosition;
      VideoProgressService.instance
          .update(_progressKey, pos, state.duration, force: true);
    } catch (_) {}
  }

  /// ✅ [RESUME] تشغيل أول مرة: نقرأ آخر موضع محفوظ (لو موجود) ونبدأ منه.
  /// بيستخدم نفس آلية _pendingResumePosition الموجودة أصلاً لتبديل الجودة.
  Future<void> _startInitialPlayback() async {
    Duration? resumeAt;
    try {
      resumeAt = await VideoProgressService.instance
          .getResumePosition(_progressKey);
    } catch (_) {}
    if (!mounted || _isDisposing) return;

    final url = _streamsMap[_currentQuality];
    if (url == null) return;

    if (resumeAt != null && resumeAt > Duration.zero) {
      // عشان لو حصل خطأ شبكة قبل أول tick، «إعادة المحاولة» ترجع لنفس النقطة.
      _lastKnownPosition = resumeAt;
    }
    await _playVideo(url, startAt: resumeAt);

    // شبكة أمان: نتأكد إن الاستئناف اتطبّق فعلاً ونعيد الـ seek لو لأ.
    if (resumeAt != null && resumeAt > Duration.zero) {
      unawaited(_ensureResumeApplied(resumeAt));
    }
  }

  /// ✅ [RESUME-FIX] بعد ما الفيديو يخلّص تحميل نراقب أول ثواني: لو الموضع
  /// لسه في بداية الفيديو (<5 ثواني) رغم إن المطلوب الاستئناف من [target]،
  /// نعيد الـ seek (بحد أقصى 3 مرات، ولمدة ~45 ثانية).
  Future<void> _ensureResumeApplied(Duration target) async {
    if (target < const Duration(seconds: 8)) return;
    final deadline = DateTime.now().add(const Duration(seconds: 45));
    DateTime? loadedAt;
    int reseeks = 0;

    while (DateTime.now().isBefore(deadline)) {
      await Future.delayed(const Duration(milliseconds: 1000));
      if (!mounted || _isDisposing || _isError) return;

      if (_isVideoLoading || _pendingResumePosition != null) {
        loadedAt = null; // لسه بيحمّل (أو بيبدّل جودة) — ابدأ العدّ من جديد
        continue;
      }
      loadedAt ??= DateTime.now();

      try {
        final state = _player.state;
        if (reseeks < 3 &&
            state.duration > Duration.zero &&
            state.position < const Duration(seconds: 5)) {
          reseeks++;
          debugPrint('⏩ Resume re-seek #$reseeks → $target '
              '(position was ${state.position})');
          _acquireSeekLock(const Duration(seconds: 2));
          _progressHoldUntil = DateTime.now().add(const Duration(seconds: 3));
          await _player.seek(target);
        }
      } catch (_) {}

      if (DateTime.now().difference(loadedAt) >= const Duration(seconds: 8)) {
        return;
      }
    }
  }

  /// 🔒 false = الصوت رايح لكارت وهمي، فالتشغيل اتمنع.
  Future<bool> _checkAudioDevice() async {
    final cfg = SecurityConfig.instance;
    // 🛡️ مقفول تمامًا من لوحة التحكم (لا حجب ولا مراقبة): ماننفّذش الفحص أصلًا.
    if (!cfg.runs('virtual_audio')) return true;
    final name = (await NativeSecurity.defaultAudioOutput())?.toLowerCase();
    if (name == null ||
        !SecurityPolicy.virtualAudioMarkers.any(name.contains)) {
      return true;
    }
    final enforce = cfg.enforce('virtual_audio');
    SecurityReporter.report('virtual_audio_device',
        detail: name, enforced: enforce, checkId: 'virtual_audio');
    if (!enforce) return true; // مراقبة فقط
    if (mounted && !_isDisposing) {
      _blockForAudio(WindowsTexts.virtualAudioDevice(context));
    }
    return false;
  }

  void _blockForAudio(String message) {
    _saveProgressNow();
    setState(() {
      _isError = true;
      _errorPosition = _lastKnownPosition;
      _errorMessage = message;
      _isVideoLoading = false;
    });
    _player.stop().catchError((_) {});
  }

  // ───────────────────── 🔊 [UNDERRUN-GUARD] ─────────────────────

  /// بيتنادى لكل تحذير `Under-run` من mpv. لو وصلنا [_kUnderrunBurst] تحذير في
  /// [_kUnderrunWindow] يبقى الصوت الحصري بيقطّع فعليًا → [_onUnderrunStorm].
  void _noteUnderrun() {
    _underrunTotal++;
    if (!_exclusiveAudio || _isDisposing || !mounted) return;
    if (_underrunBusy || _audioFailBusy) return;
    if (_underrunGaveUp.contains(_profileStoreKey)) return;
    if (!SecurityConfig.instance.enabled('audio_underrun_guard')) return;
    final now = DateTime.now();
    _underrunTimes.add(now);
    final cutoff = now.subtract(_kUnderrunWindow);
    while (_underrunTimes.isNotEmpty && _underrunTimes.first.isBefore(cutoff)) {
      _underrunTimes.removeAt(0);
    }
    if (_underrunTimes.length < _kUnderrunBurst) return;
    _underrunTimes.clear();
    unawaited(_onUnderrunStorm());
  }

  Future<void> _onUnderrunStorm() async {
    if (_isDisposing || !mounted || !_exclusiveAudio || _underrunBusy) return;
    _underrunBusy = true;
    _profileStableTimer?.cancel();
    try {
      final curSig = _profileSig(_exclusiveProfiles[_exclusiveProfileIdx]);
      // البروفايل ده بيقطّع: ما يتفضّلش محفوظ كاختيار "شغّال" للجهاز.
      if (_exclusiveProfileByDevice[_profileStoreKey] == curSig) {
        _exclusiveProfileByDevice.remove(_profileStoreKey);
      }
      unawaited(AudioProfileStore.forget(_profileStoreKey, curSig));
      _forgetSavedBuffer(); // 🔊 [BUF-SAVE] النتيجة المحفوظة بقت مش صالحة
      _reportUnderrun('audio_underrun_detected', curSig);

      final canSwitch =
          _exclusiveProfileIdx < _exclusiveProfiles.length - 1 &&
              _underrunSwitches < _kUnderrunMaxSwitches;
      if (canSwitch) {
        _underrunSwitches++;
        _exclusiveProfileIdx++;
        _lastProfileSwitch = DateTime.now();
        SecurityLog.write('player',
            'under-run storm on $curSig → trying profile #$_exclusiveProfileIdx ${_exclusiveProfiles[_exclusiveProfileIdx]}');
        await _applyExclusiveProfile(_exclusiveProfileIdx);
        final resumeAt = _lastKnownPosition > Duration.zero
            ? _lastKnownPosition
            : _pendingResumePosition;
        final url = _streamsMap[_currentQuality];
        if (url != null && mounted && !_isDisposing) {
          await _playVideo(url, startAt: resumeAt);
        }
        return;
      }

      // كل البروفايلات المتاحة بتقطّع. مانرجعش للوضع المشترك (سياسة الحماية
      // الحصرية) ولا نوقف الفيديو؛ نبلّغ مرة واحدة ونوجّه الطالب لتغيير الصيغة.
      _underrunGaveUp.add(_profileStoreKey);
      _reportUnderrun('audio_underrun_exhausted', curSig);
      _showUnderrunHelp();
    } finally {
      _underrunBusy = false;
    }
  }

  /// بعد ما البروفايل يفضل شغّال [_kProfileStableAfter] من غير storm نحفظه
  /// كاختيار ثابت للجهاز ده (في الذاكرة + على الديسك).
  void _scheduleProfileStable() {
    _profileStableTimer?.cancel();
    if (!_exclusiveAudio || _exclusiveFellBack) return;
    final idx = _exclusiveProfileIdx;
    _profileStableTimer = Timer(_kProfileStableAfter, () {
      if (!mounted || _isDisposing || idx != _exclusiveProfileIdx) return;
      // البروفايل: بنحفظه بس لو مش الأول (الأول هو البداية الافتراضية أصلًا).
      if (idx > 0) {
        final sig = _profileSig(_exclusiveProfiles[idx]);
        _exclusiveProfileByDevice[_profileStoreKey] = sig;
        unawaited(AudioProfileStore.save(_profileStoreKey, sig));
      }
      // 🔊 [BUF-SAVE] الـ buffer اللي ثبت: الكبير لو مطبّق، أو الافتراضي لو
      // الجهاز رفض الكبير / اشتغل بالافتراضي. لو الخيار مش مدعوم (libmpv
      // قديم) مفيش حاجة تتحفظ.
      final String? tag = _exclBufApplied
          ? '$_kExclusiveBufferUs'
          : (_exclBufState == 'fallback-default' ||
                  _exclBufState == 'default-pass' ||
                  _exclBufState == 'saved-default' ||
                  _exclBufState.startsWith('skipped')
              ? 'default'
              : null);
      if (tag != null && _exclBufByDevice[_bufStoreKey] != tag) {
        _exclBufByDevice[_bufStoreKey] = tag;
        unawaited(AudioProfileStore.save(_bufStoreKey, tag));
        SecurityLog.write('player',
            'exclusive buffer: stable → saved "$tag" for this device');
      }
    });
  }

  void _reportUnderrun(String event, String profileSig) {
    try {
      SecurityReporter.report(event,
          detail: 'profile=$profileSig | native=$_nativeFmtDesc',
          enforced: false,
          checkId: 'audio_underrun_guard',
          extra: <String, String>{
            'profile': profileSig,
            'profile_idx': '$_exclusiveProfileIdx/${_exclusiveProfiles.length}',
            'native_fmt': _nativeFmtDesc,
            'dev': _exclusiveDeviceKey,
            'excl_buf': '$_exclBufState req=${_kExclusiveBufferUs}us',
            'mpv_ver': _mpvVersion,
            'underruns_total': '$_underrunTotal',
            'switches': '$_underrunSwitches',
            'screen_age_s': '${_screenAge.elapsed.inSeconds}',
          },
          dedupeKey: '#$_underrunSwitches');
    } catch (_) {}
  }

  void _showUnderrunHelp() {
    if (!mounted || _isDisposing) return;
    try {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
        duration: const Duration(seconds: 15),
        content: Text(WindowsTexts.audioUnderrunHelp(context)),
      ));
    } catch (_) {}
  }

  /// 🔊 [SHARED-SPECS] بيطلب buffer حجمه [_kExclusiveBufferUs] للحصري، وبيتأكد
  /// بقراءة القيمة بعد الضبط (على libmpv القديم القراءة بتفشل = unsupported).
  /// لازم يتنادى قبل فتح الصوت. أي فشل بيتبلع: الصوت يكمّل بالـ buffer الافتراضي.
  Future<void> _applyExclusiveBuffer() async {
    // 🔊 [BUF-FALLBACK] الجهاز ده رفض الـ buffer الكبير قبل كده في التشغيلة دي:
    // نسيب الـ buffer الافتراضي للدرايفر (الـ default بتاع mpv).
    if (_exclBufRejectedDevices.contains(_exclusiveDeviceKey)) {
      _exclBufApplied = false;
      _exclBufState = 'skipped(device-rejected)';
      SecurityLog.write('player',
          'exclusive buffer: skipped, device rejected ${_kExclusiveBufferUs}us earlier → driver default');
      return;
    }
    // 🔊 [BUF-SAVE] الجهاز ده اشتغل معاه الـ buffer الافتراضي قبل كده وثبت.
    if (_savedBufMode == 'default') {
      _exclBufApplied = false;
      _exclBufState = 'saved-default';
      SecurityLog.write('player',
          'exclusive buffer: using saved result for this device → driver default');
      return;
    }
    final p = _player.platform as dynamic;
    var state = 'unsupported';
    var readBack = 'n/a';
    try {
      await p.setProperty('wasapi-exclusive-buffer', '$_kExclusiveBufferUs');
    } catch (_) {
      readBack = 'set-ERR';
    }
    try {
      final v = await p
          .getProperty('wasapi-exclusive-buffer')
          .timeout(const Duration(milliseconds: 700));
      readBack = (v?.toString() ?? '').trim();
    } catch (_) {
      if (readBack != 'set-ERR') readBack = 'get-ERR';
    }
    if (readBack == '$_kExclusiveBufferUs') {
      state = 'applied';
    } else if (readBack.isNotEmpty &&
        readBack != 'n/a' &&
        !readBack.endsWith('ERR')) {
      state = 'unexpected($readBack)';
    }
    if (_mpvVersion == 'unknown') {
      try {
        final v = await p
            .getProperty('mpv-version')
            .timeout(const Duration(milliseconds: 700));
        final s = (v?.toString() ?? '').trim();
        if (s.isNotEmpty) _mpvVersion = s.length > 60 ? s.substring(0, 60) : s;
      } catch (_) {}
    }
    _exclBufState = state;
    _exclBufApplied = state == 'applied';
    SecurityLog.write('player',
        'exclusive buffer: requested=${_kExclusiveBufferUs}us state=$state readBack=$readBack mpv=$_mpvVersion');
    if (!_exclBufProbeReported) {
      _exclBufProbeReported = true;
      try {
        SecurityReporter.report('audio_exclusive_buffer_probe',
            detail: 'state=$state req=${_kExclusiveBufferUs}us | $_mpvVersion',
            enforced: false,
            checkId: 'audio_underrun_guard',
            extra: <String, String>{
              'state': state,
              'requested_us': '$_kExclusiveBufferUs',
              'read_back': readBack,
              'saved_buf': _savedBufMode ?? 'none',
              'mpv_ver': _mpvVersion,
              'native_fmt': _nativeFmtDesc,
            },
            dedupeKey: state);
      } catch (_) {}
    }
  }

  /// 🔊 [BUF-FALLBACK] بيرجّع الـ buffer للافتراضي (`default` = period الدرايفر)
  /// ويعلّم الجهاز عشان الشاشات الجاية ماتجرّبش الـ buffer الكبير تاني. بلاغ
  /// واحد لكل جهاز في التشغيلة. الفتح من جديد بيعمله المنادي.
  Future<void> _dropExclusiveBuffer(String? errorText) async {
    _exclBufApplied = false;
    _exclBufDefaultTrialPending = true;
    _forgetSavedBuffer();
    _exclBufRejectedDevices.add(_exclusiveDeviceKey);
    _exclBufState = 'fallback-default';
    try {
      await (_player.platform as dynamic)
          .setProperty('wasapi-exclusive-buffer', 'default');
    } catch (_) {}
    SecurityLog.write('player',
        'exclusive audio failed with ${_kExclusiveBufferUs}us buffer → retrying with the driver default buffer');
    try {
      final err = errorText ?? '';
      SecurityReporter.report('audio_exclusive_buffer_fallback',
          detail:
              'req=${_kExclusiveBufferUs}us rejected → default | native=$_nativeFmtDesc | $_mpvVersion',
          enforced: false,
          checkId: 'audio_underrun_guard',
          extra: <String, String>{
            'requested_us': '$_kExclusiveBufferUs',
            'native_fmt': _nativeFmtDesc,
            'mpv_ver': _mpvVersion,
            'dev': _exclusiveDeviceKey,
            'error': err.length > 300 ? err.substring(0, 300) : err,
          },
          dedupeKey: _exclusiveDeviceKey);
    } catch (_) {}
  }

  /// 🔊 [DEFAULT-PASS] بيبدّل للـ buffer الافتراضي ويرجع لأول بروفايل بعد #0
  /// (الـ #0 اتجرّب بالافتراضي في محاولة العزل). الفتح من جديد بيعمله المنادي.
  Future<void> _startDefaultBufferPass(String? errorText) async {
    _exclBufDefaultPassStarted = true;
    _exclBufApplied = false;
    _exclBufDefaultTrialPending = false;
    _exclBufRejectedDevices.add(_exclusiveDeviceKey);
    _exclBufState = 'default-pass';
    try {
      await (_player.platform as dynamic)
          .setProperty('wasapi-exclusive-buffer', 'default');
    } catch (_) {}
    _exclusiveProfileIdx = 1;
    _lastProfileSwitch = DateTime.now();
    SecurityLog.write('player',
        'all profiles failed with ${_kExclusiveBufferUs}us → second pass with the driver default buffer, profile #1 ${_exclusiveProfiles[1]}');
    await _applyExclusiveProfile(_exclusiveProfileIdx);
    try {
      final err = errorText ?? '';
      SecurityReporter.report('audio_exclusive_default_pass',
          detail: 'all profiles failed with ${_kExclusiveBufferUs}us | native=$_nativeFmtDesc | $_mpvVersion',
          enforced: false,
          checkId: 'audio_underrun_guard',
          extra: <String, String>{
            'native_fmt': _nativeFmtDesc,
            'mpv_ver': _mpvVersion,
            'dev': _exclusiveDeviceKey,
            'profiles': '${_exclusiveProfiles.length}',
            'error': err.length > 300 ? err.substring(0, 300) : err,
          },
          dedupeKey: _exclusiveDeviceKey);
    } catch (_) {}
  }

  /// 🔊 [BUF-FALLBACK] محاولة الـ buffer الافتراضي فشلت: الـ buffer الكبير مش
  /// هو السبب، فنرجّعه ونشيل علامة "الجهاز رفضه".
  Future<void> _restoreExclusiveBuffer() async {
    _exclBufDefaultTrialPending = false;
    _exclBufRejectedDevices.remove(_exclusiveDeviceKey);
    try {
      await (_player.platform as dynamic)
          .setProperty('wasapi-exclusive-buffer', '$_kExclusiveBufferUs');
      _exclBufApplied = true;
      _exclBufState = 'restored(not-buffer)';
    } catch (_) {}
    SecurityLog.write('player',
        'exclusive audio failed with the default buffer too → buffer is not the cause, back to ${_kExclusiveBufferUs}us');
  }

  /// 🔊 [BUF-SAVE] امسح نتيجة الـ buffer المحفوظة لجهاز الصوت ده (ذاكرة + ديسك).
  void _forgetSavedBuffer() {
    final k = _bufStoreKey;
    final v = _exclBufByDevice.remove(k) ?? _savedBufMode;
    _savedBufMode = null;
    if (v != null) unawaited(AudioProfileStore.forget(k, v));
  }

  Future<void> _applyExclusiveProfile(int i) =>
      _applyProfileMap(_exclusiveProfiles[i]);

  Future<void> _applyProfileMap(Map<String, String> profile) async {
    for (final e in profile.entries) {
      try {
        await (_player.platform as dynamic).setProperty(e.key, e.value);
      } catch (_) {}
    }
  }

  /// 🔊 بيبني قايمة البروفايلات: الـ Default Format الحقيقي للجهاز (لو اتقرا)
  /// في الأول، وبعده القايمة الثابتة القديمة بدون تكرار. أي فشل (قراءة، تحويل،
  /// صيغة غريبة) = نرجع للقايمة الثابتة زي ما كانت بالظبط.
  Future<List<Map<String, String>>> _buildExclusiveProfiles() async {
    try {
      final f = await NativeSecurity.defaultAudioFormat();
      _nativeFmtDesc = f?.toString() ?? 'unavailable';
      if (f == null) return _staticProfiles;
      final ch = f.mpvChannels;
      final fmt = f.mpvFormat;
      if (ch == null || fmt == null) {
        _nativeFmtDesc = '$_nativeFmtDesc (unsupported-by-mpv)';
        return _staticProfiles;
      }
      final native = <String, String>{
        'audio-channels': ch,
        'audio-format': fmt,
        'audio-samplerate': '${f.sampleRate}',
      };
      final list = <Map<String, String>>[];
      void addUnique(Map<String, String> p) {
        if (!list.any((q) => _profileSig(q) == _profileSig(p))) list.add(p);
      }

      // 🔊 [SHARED-SPECS] أول محاولة بنفس صيغة الوضع المشترك (float 32-bit،
      // نفس معدل العينات، stereo) + buffer 50ms (راجع _applyExclusiveBuffer).
      // لو الجهاز رفض float في الحصري، mpv بيتفاوض لوحده أو الفشل بينزّلنا
      // للبروفايل اللي بعده (s16...) بنفس الـ buffer، والبروفايل الشغّال بيتحفظ.
      addUnique(<String, String>{
        'audio-channels': ch,
        'audio-format': 'float',
        'audio-samplerate': '${f.sampleRate}',
      });

      // 🔊 [S16-FIRST] صيغة الجهاز الأوسع من 16-bit (خصوصًا 24-bit جوه حاوية
      // 32-bit على درايفرات Realtek) كانت بتعمل under-runs متواصلة في الوضع
      // الحصري من أول ٠٫١ ثانية. نبدأ بـ s16 بنفس معدل العينات، والصيغة
      // الأصلية احتياطي (لو الجهاز رفض s16 فتح الصوت بيفشل والسلسلة
      // الحالية في _onAudioOutputFailed بتنزل للي بعده لوحدها).
      if (f.isFloat || f.bits > 16) {
        addUnique(<String, String>{
          'audio-channels': ch,
          'audio-format': 's16',
          'audio-samplerate': '${f.sampleRate}',
        });
      }
      addUnique(native);
      for (final p in _staticProfiles) {
        addUnique(p);
      }
      SecurityLog.write('player',
          'exclusive audio: device default format = $_nativeFmtDesc → first profile ${list.first}');
      return list;
    } catch (e) {
      _nativeFmtDesc = 'ERR($e)';
      return _staticProfiles;
    }
  }

  /// 🔒 الجهاز رفض فتح الصوت (غالبًا رفض الوضع الحصري).
  /// [errorText] نص خطأ mpv الأصلي (متنضّف) — بيدخل في تقرير التشخيص.
  Future<void> _onAudioOutputFailed([String? errorText]) async {
    if (_isDisposing || !mounted) return;
    if (!_exclusiveAudio) {
      // 🩺 فشل الصوت حتى بعد الرجوع للوضع العادي = المشكلة في الجهاز/الدرايفر
      // نفسه مش في الوضع الحصري. نبلّغ مرة واحدة بس في الشاشة.
      if (_exclusiveFellBack && !_sharedFailReported) {
        _sharedFailReported = true;
        unawaited(_reportAudioFailure('audio_shared_failed', errorText, false));
      }
      return;
    }
    if (_audioFailBusy) return; // نفس الفشل ممكن يوصل كذا مرة من mpv

    // 🔊 جرّب البروفايل اللي بعده قبل ما نبلّغ أو نحجب أو نرجع للمشترك.
    // الأخطاء القديمة بتوصل بعد إعادة الفتح بشوية فبنتجاهل أي خطأ جوّه 1.5 ثانية.
    if (DateTime.now().difference(_lastProfileSwitch) >
        const Duration(milliseconds: 1500)) {
      // 🔊 [BUF-FALLBACK] أول فشل لفتح الصوت والـ buffer الكبير مطبّق: ممكن
      // الدرايفر رافض الحجم ده. نجرّب الـ buffer الافتراضي بنفس البروفايل
      // الأول، قبل ما نغيّر الصيغة (كل البروفايلات بتستخدم نفس الـ buffer،
      // فتغيير الصيغة لوحده مش هيحل رفض الـ buffer).
      if (_exclBufApplied && !_exclBufFallbackTried) {
        _exclBufFallbackTried = true;
        _audioFailBusy = true;
        try {
          await _dropExclusiveBuffer(errorText);
          _lastProfileSwitch = DateTime.now();
          final resumeAtB = _lastKnownPosition > Duration.zero
              ? _lastKnownPosition
              : _pendingResumePosition;
          final urlB = _streamsMap[_currentQuality];
          if (urlB != null && mounted && !_isDisposing) {
            await _playVideo(urlB, startAt: resumeAtB);
          }
        } finally {
          _audioFailBusy = false;
        }
        return;
      }
      // 🔊 [BUF-FALLBACK] محاولة الـ buffer الافتراضي فشلت هي كمان = الـ buffer
      // مش السبب (صيغة، أو الجهاز مشغول...): نرجّع الكبير ونكمّل البروفايلات.
      if (_exclBufDefaultTrialPending) {
        await _restoreExclusiveBuffer();
      }
      // البروفايل المحفوظ لهذا الجهاز فشل → امسحه (ممكن الدرايفر/الجهاز اتغيّر).
      final failedSig = _profileSig(_exclusiveProfiles[_exclusiveProfileIdx]);
      if (_exclusiveProfileByDevice[_profileStoreKey] == failedSig) {
        _exclusiveProfileByDevice.remove(_profileStoreKey);
      }
      unawaited(AudioProfileStore.forget(_profileStoreKey, failedSig));
      _forgetSavedBuffer(); // 🔊 [BUF-SAVE] النتيجة المحفوظة بقت مش صالحة
      if (_exclusiveProfileIdx < _exclusiveProfiles.length - 1) {
        _audioFailBusy = true;
        try {
          _exclusiveProfileIdx++;
          _lastProfileSwitch = DateTime.now();
          SecurityLog.write('player',
              'exclusive audio failed → trying profile #$_exclusiveProfileIdx ${_exclusiveProfiles[_exclusiveProfileIdx]}');
          await _applyExclusiveProfile(_exclusiveProfileIdx);
          final resumeAt0 = _lastKnownPosition > Duration.zero
              ? _lastKnownPosition
              : _pendingResumePosition;
          final url0 = _streamsMap[_currentQuality];
          if (url0 != null && mounted && !_isDisposing) {
            await _playVideo(url0, startAt: resumeAt0);
          }
        } finally {
          _audioFailBusy = false;
        }
        return;
      }
      // 🔊 [DEFAULT-PASS] كل البروفايلات بالـ buffer الكبير فشلت: لفّة تانية
      // بالـ buffer الافتراضي على البروفايلات من #1 (الـ #0 اتجرّب بيه قبل كده
      // في محاولة العزل). بتتعمل مرة واحدة، ولو كمان فشلت نكمّل للحجب/المشترك.
      if (_exclBufApplied &&
          !_exclBufDefaultPassStarted &&
          _exclusiveProfiles.length > 1) {
        _audioFailBusy = true;
        try {
          await _startDefaultBufferPass(errorText);
          final resumeAtP = _lastKnownPosition > Duration.zero
              ? _lastKnownPosition
              : _pendingResumePosition;
          final urlP = _streamsMap[_currentQuality];
          if (urlP != null && mounted && !_isDisposing) {
            await _playVideo(urlP, startAt: resumeAtP);
          }
        } finally {
          _audioFailBusy = false;
        }
        return;
      }
    } else {
      return; // خطأ متأخر من المحاولة السابقة
    }

    final requireExclusive =
        SecurityConfig.instance.enforce('exclusive_audio_required');
    _audioFailBusy = true;
    try {
      // بيجمع التشخيص (بحد أقصى ~2.5 ثانية) قبل ما نوقف المشغّل أو نغيّر أي إعداد.
      await _reportAudioFailure('audio_exclusive_failed', errorText, requireExclusive);
    } finally {
      _audioFailBusy = false;
    }
    if (!_exclusiveAudio || _isDisposing || !mounted) return;
    if (requireExclusive) {
      _blockForAudio(WindowsTexts.exclusiveAudioUnavailable(context));
      return;
    }
    // الرجوع للوضع العادي وإعادة فتح المصدر من نفس المكان.
    _exclusiveAudio = false;
    _exclusiveFellBack = true;
    final resumeAt = _lastKnownPosition > Duration.zero
        ? _lastKnownPosition
        : _pendingResumePosition;
    await (_player.platform as dynamic).setProperty('audio-exclusive', 'no');
    await _applyProfileMap(_autoProfile); // رجّع القنوات/الصيغة للوضع الطبيعي في المشترك
    final url = _streamsMap[_currentQuality];
    if (url != null && mounted && !_isDisposing) {
      await _playVideo(url, startAt: resumeAt);
    }
  }

  // ───────────────────────── 🩺 [AUDIO-DIAG] ─────────────────────────
  static final RegExp _audioLogRe = RegExp(
      r'audio|wasapi|exclusive|sound|device',
      caseSensitive: false);

  String _audioT() =>
      '+${(_screenAge.elapsedMilliseconds / 1000).toStringAsFixed(1)}s';

  void _ringAdd(List<String> ring, String line, int cap) {
    ring.add(line);
    while (ring.length > cap) {
      ring.removeAt(0);
    }
  }

  /// آخر ~N حرف من ring (الأحدث هو الأهم).
  String _ringTail(List<String> ring, int maxChars) {
    final joined = ring.join(' ⏎ ');
    return joined.length <= maxChars
        ? joined
        : '…${joined.substring(joined.length - maxChars)}';
  }

  /// بيلتقط رسائل mpv الخاصة بالصوت (ao/ad/af + أي سطر فيه wasapi/audio/…)
  /// وآخر التحذيرات/الأخطاء، ويحسب نجاح فتح الصوت من سطر `AO: [..]`.
  void _captureMpvAudioLog(PlayerLog l) {
    try {
      // 🔊 [UNDERRUN-GUARD] رسالة بتتكرر عشرات المرات في الثانية: نعدّها بس
      // (من غير ما تزاحم الـ rings اللي فيها تشخيص الفشل).
      if (l.level == 'warn' && l.text.startsWith('Under-run')) {
        _noteUnderrun();
        return;
      }
      final p = l.prefix;
      final isAudio = p == 'ao' ||
          p.startsWith('ao/') ||
          p == 'ad' ||
          p.startsWith('ad/') ||
          p == 'af' ||
          p.startsWith('af/') ||
          _audioLogRe.hasMatch(l.text);
      final isWarn =
          l.level == 'warn' || l.level == 'error' || l.level == 'fatal';
      if (!isAudio && !isWarn) return;
      var text = LocalVideoProxy.scrub(l.text.trim().replaceAll('\n', ' '));
      if (text.length > 220) text = '${text.substring(0, 220)}…';
      final line = '${_audioT()} [${l.level}] ${l.prefix}: $text';
      if (isAudio) _ringAdd(_audioLogRing, line, 60);
      if (isWarn) _ringAdd(_warnLogRing, line, 12);
      // mpv بيطبع `AO: [wasapi] 44100Hz stereo 2ch s16` لما الصوت يفتح فعلًا.
      if (l.text.startsWith('AO: [')) {
        _audioOkTotal++;
        _underrunTimes.clear(); // AO جديد: العدّ يبدأ من الصفر
        _audioLastOk = '${_audioT()} $text | excl=$_exclusiveAudio';
        if (_exclusiveAudio && !_exclusiveFellBack) {
          _exclBufDefaultTrialPending = false; // الصوت فتح: المحاولة نجحت
          // ما نحفظش النتيجة بمجرد ما يفتح: بنستنى يثبت من غير under-runs.
          _scheduleProfileStable();
          if (_exclusiveProfileIdx > 0 && !_profileOkReported) {
            _profileOkReported = true;
            SecurityReporter.report('audio_exclusive_profile_ok',
                detail:
                    'exclusive opened with profile #$_exclusiveProfileIdx ${_exclusiveProfiles[_exclusiveProfileIdx]} | native=$_nativeFmtDesc | dev=$_exclusiveDeviceKey | $text',
                enforced: false,
                checkId: 'exclusive_audio',
                dedupeKey: '#$_exclusiveProfileIdx');
          }
        }
        if (_exclusiveFellBack && !_fallbackOkReported) {
          _fallbackOkReported = true;
          SecurityReporter.report('audio_exclusive_fallback_ok',
              detail: 'shared mode opened after exclusive failed | $text',
              enforced: false,
              checkId: 'exclusive_audio',
              dedupeKey: '#$_audioFailTotal');
        }
      }
    } catch (_) {}
  }

  void _attachAudioDiagnostics() {
    try {
      _audioDeviceSub = _player.stream.audioDevice
          .listen((d) => _noteAudioDevice('mpv-cur:${d.description}'));
      _audioDevicesSub = _player.stream.audioDevices
          .listen((l) => _noteAudioDevice('mpv-list:${l.length} devices'));
      unawaited(_sampleOsAudioDevice());
    } catch (_) {}
  }

  void _noteAudioDevice(String what) {
    if (_audioDeviceHistory.isNotEmpty &&
        _audioDeviceHistory.last.endsWith(what)) {
      return;
    }
    _ringAdd(_audioDeviceHistory, '${_audioT()} $what', 14);
  }

  Future<void> _sampleOsAudioDevice() async {
    try {
      final n = await NativeSecurity.defaultAudioOutput();
      _noteAudioDevice('os-default:${n ?? '?'}');
    } catch (_) {}
  }

  String _curMpvDevice() {
    try {
      final d = _player.state.audioDevice;
      return d.description.isEmpty ? d.name : d.description;
    } catch (_) {
      return '?';
    }
  }

  /// بيجمع تشخيص مفصّل عن الصوت وقت الفشل. كل قيمة داخل try/catch وبحدود وقت،
  /// فمفيش حاجة هنا ممكن تعلّق مسار الفشل أو تكسره.
  Future<Map<String, String>> _collectAudioDiagnostics({
    required String? errorText,
    required bool enforced,
  }) async {
    final out = <String, String>{};
    final cfg = SecurityConfig.instance;

    Future<String> prop(String name) async {
      try {
        final v = await (_player.platform as dynamic)
            .getProperty(name)
            .timeout(const Duration(milliseconds: 700));
        final str = v?.toString() ?? '';
        if (str.isEmpty) return '-';
        return str.length > 120 ? '${str.substring(0, 120)}…' : str;
      } catch (_) {
        return 'n/a';
      }
    }

    // خصائص mpv: تأكيد إن الحصري كان مطلوب + شكل الخرج + شكل المصدر.
    const props = <String>[
      'ao',
      'current-ao',
      'audio-device',
      'audio-exclusive',
      'wasapi-exclusive-buffer',
      'mpv-version',
      'audio-codec-name',
      'audio-out-params/samplerate',
      'audio-out-params/channel-count',
      'audio-out-params/format',
      'audio-samplerate',
      'audio-channels',
      'audio-format',
    ];
    List<String> results;
    try {
      results = await Future.wait<String>(<Future<String>>[
        NativeSecurity.defaultAudioOutput().then((v) => v ?? 'null'),
        ...props.map(prop),
      ]).timeout(const Duration(milliseconds: 2500),
          onTimeout: () => List<String>.filled(props.length + 1, 'timeout'));
    } catch (_) {
      results = List<String>.filled(props.length + 1, 'err');
    }

    out['diag_v'] = '2';
    out['diag_native_fmt'] = _nativeFmtDesc;
    out['diag_excl_buf'] = '$_exclBufState req=${_kExclusiveBufferUs}us';
    out['diag_profiles'] =
        '${_exclusiveProfiles.length} profiles, current=#$_exclusiveProfileIdx';
    out['diag_error'] = (errorText ?? 'n/a').length > 600
        ? errorText!.substring(0, 600)
        : (errorText ?? 'n/a');
    out['diag_os_default_dev'] = results[0];
    out['diag_mpv_cur_dev'] = _curMpvDevice();
    try {
      final devs = _player.state.audioDevices;
      out['diag_mpv_dev_list'] = 'count=${devs.length}: ' +
          devs
              .map((d) => d.description.isEmpty ? d.name : d.description)
              .join(' | ');
    } catch (e) {
      out['diag_mpv_dev_list'] = 'ERR($e)';
    }
    final pairs = <String>[];
    for (var i = 0; i < props.length; i++) {
      pairs.add('${props[i]}=${results[i + 1]}');
    }
    out['diag_mpv_props'] = pairs.join(', ');
    try {
      final ap = _player.state.audioParams;
      final tr = _player.state.track.audio;
      out['diag_src_audio'] =
          'fmt=${ap.format} rate=${ap.sampleRate} ch=${ap.channels}/${ap.channelCount} '
          'track=${tr.id}/${tr.language ?? '-'} tracks=${_player.state.tracks.audio.length} '
          'extAudio=$_dbgHasExtAudio';
    } catch (e) {
      out['diag_src_audio'] = 'ERR($e)';
    }
    try {
      final st = _player.state;
      final sinceOpen = _dbgOpenAt == null
          ? -1
          : DateTime.now().difference(_dbgOpenAt!).inMilliseconds;
      out['diag_phase'] = 'gen=$_playGeneration q=$_currentQuality '
          'loading=$_isVideoLoading srcOpened=$_sourceOpened '
          'playing=${st.playing} pos=${st.position.inSeconds}s '
          'dur=${st.duration.inSeconds}s sinceOpen=${sinceOpen}ms '
          'screenAge=${_screenAge.elapsed.inSeconds}s';
    } catch (e) {
      out['diag_phase'] = 'ERR($e)';
    }
    out['diag_cfg'] = 'exclusive_audio=${cfg.enabled('exclusive_audio')} '
        'required(enforced)=$enforced '
        'virtual_audio_runs=${cfg.runs('virtual_audio')} '
        'fellBack=$_exclusiveFellBack profile=#$_exclusiveProfileIdx';
    out['diag_counts'] = 'failTotal=$_audioFailTotal okTotal=$_audioOkTotal '
        'lastOk=${_audioLastOk ?? 'none-this-run'}';
    out['diag_dev_history'] = _ringTail(_audioDeviceHistory, 700);
    out['diag_mpv_audio_log'] = _ringTail(_audioLogRing, 2000);
    out['diag_mpv_warn_log'] = _ringTail(_warnLogRing, 900);
    try {
      out['diag_env'] = 'os=${Platform.operatingSystemVersion} '
          'locale=${Platform.localeName} cpus=${Platform.numberOfProcessors}';
    } catch (_) {}
    return out;
  }

  /// بيبعت تقرير تفصيلي (بحد أدنى 5 ثواني بين بلاغين عشان تكرار أحداث mpv).
  Future<void> _reportAudioFailure(
      String event, String? errorText, bool enforced) async {
    try {
      final now = DateTime.now();
      final last = _audioLastFailAt[event]; // لكل حدث على حدة
      if (last != null &&
          now.difference(last) < const Duration(seconds: 5)) {
        return;
      }
      _audioLastFailAt[event] = now;
      _audioFailTotal++;
      final diag =
          await _collectAudioDiagnostics(errorText: errorText, enforced: enforced);
      final err = (errorText ?? 'n/a').replaceAll('\n', ' ');
      SecurityReporter.report(event,
          detail: 'dev=${diag['diag_os_default_dev']} | '
              'fail#$_audioFailTotal ok#$_audioOkTotal | '
              '${err.length > 70 ? err.substring(0, 70) : err}',
          enforced: enforced,
          checkId: 'exclusive_audio',
          extra: diag,
          dedupeKey: '#$_audioFailTotal');
    } catch (_) {}
  }

  Future<void> _playVideo(String url, {Duration? startAt}) async {
    if (_isDisposing) return;
    if (!await _checkAudioDevice()) {
      // نحافظ على موضع الاستئناف لزر إعادة المحاولة.
      if (startAt != null) _errorPosition = startAt;
      return;
    }
    if (!mounted || _isDisposing) return;
    final int playGen = ++_playGeneration;
    _sourceOpened = false; // ✅ [AUTOPLAY-FIX-2] تجاهل أحداث buffering القديمة
    _hwdecErrCount = 0;
    _switchingSource = true; // 🛠 [STALE-ERROR-FIX]
    _transientErrorTimer?.cancel();
    SecurityLog.write('player',
        'playVideo gen=$playGen START quality=$_currentQuality startAt=${startAt?.inSeconds}s exclusiveAudio=$_exclusiveAudio'); // 🩺 [DIAG]

    // 🔒 [الجزء 3] أي بروكسي محلي من مصدر سابق (جودة مختلفة/محاولة سابقة)
    // بقى مصادره قديمة — اقفله قبل ما نبدأ مصدر جديد. بنمسح المتغيّر فورًا
    // عشان أي _handle لسه شغال من الجلسة القديمة يكمّل من غير ما يلمس
    // مصدر الجلسة الجديدة بالغلط.
    final staleProxy = _videoProxy;
    _videoProxy = null;

    // ✅ [QUALITY-SWITCH RESUME FIX] نخزّن الهدف هنا فقط. الـ seek الفعلي
    // يحدث لاحقًا داخل مستمع buffering أعلاه، بعد أن يصبح المصدر الجديد
    // قابلاً للـ seek فعلياً — انظر الشرح هناك.
    _pendingResumePosition =
        (startAt != null && startAt != Duration.zero) ? startAt : null;

    // ✅ [RETRY-SEEK-FIX] نصفّر آخر موضع معروف فقط عند بدء مصدر جديد من الصفر
    // (لا عند الاستئناف بعد خطأ شبكة) حتى لا تُلوَّث القيمة بموضع مصدر سابق.
    if (startAt == null || startAt == Duration.zero) {
      _lastKnownPosition = Duration.zero;
    }

    setState(() {
      _isVideoLoading = true;
      _stabilizingCountdown = 0;
    });
    _countdownTimer?.cancel();

    // ✅ [SEEK-LOCK] Acquire a lock so any position events during load
    // are ignored. Released automatically after playback is stable.
    _acquireSeekLock(const Duration(seconds: 4));

    try {
      String playUrl = url;
      String? audioUrl;


      if (url.contains('|')) {
        final parts = url.split('|');
        playUrl = parts[0];
        if (parts.length > 1) audioUrl = parts[1];
      }

{
        if (audioUrl == null && widget.preReadyAudioUrl != null) {
          audioUrl = widget.preReadyAudioUrl;
        }
      }

      // المشغّل يقفل اتصالاته الأول، وبعدين نقفل البروكسي القديم.
      await _player.stop();
      await staleProxy?.stop();
      // 🛠 [STALE-ERROR-FIX] أحداث الخطأ من المصدر القديم بتوصل بعد stop() بشوية.
      await Future.delayed(const Duration(milliseconds: 400));
      if (playGen == _playGeneration) _switchingSource = false;

      final bool isYoutubeSource = playUrl.contains('googlevideo.com');
      final headers = isYoutubeSource ? _youtubeHeaders : _serverHeaders;
      SecurityLog.write('player',
          'gen=$playGen source host=${Uri.tryParse(playUrl)?.host} youtube=$isYoutubeSource hasExternalAudio=${audioUrl != null} isHls=${playUrl.toLowerCase().contains('.m3u8')}'); // 🩺 [DIAG]

      // 🔒 [الجزء 3] يوتيوب مش محتوانا (وروابطه مربوطة بالـ IP بتاع الطالب
      // وقت الطلب، فتمريرها عبر بروكسي محلي غالبًا هيكسرها) — نسيبها زي ما
      // هي. لأي حاجة تانية، نحاول نبدّل الرابط الحقيقي برابط محلي؛ لو فشل
      // لأي سبب، playUrl/audioUrl بيفضلوا زي ما كانوا (fallback آمن تلقائي).
      if (!isYoutubeSource) {
        final proxy = await LocalVideoProxy.startFor(playUrl);
        if (proxy != null && playGen == _playGeneration) {
          _videoProxy = proxy;
          playUrl = proxy.primaryUrl;
          if (audioUrl != null) {
            audioUrl = proxy.proxyUrlFor(audioUrl) ?? audioUrl;
          }
        } else {
          // فات تبديل الجيل أثناء الانتظار (مستخدم بدّل فيديو بسرعة) أو فشل
          // البدء — في الحالتين اقفل أي بروكسي اتعمل ومايتسيبش معلّق.
          unawaited(proxy?.stop());
        }
        SecurityLog.write('player',
            'gen=$playGen proxy=${_videoProxy == null ? 'NONE (direct URL to mpv)' : (_videoProxy!.isSecure ? 'HTTPS loopback' : 'HTTP loopback')} stale=${proxy != null && _videoProxy == null}'); // 🩺 [DIAG]
      }

      // 🔒 الوصلة المحلية بالبروكسي بـ TLS بشهادة self-signed، فمحتاجين نوقف
      // التحقق منها في المشغّل (للوصلة دي بس). بنرجّعه 'yes' في أي حالة تانية
      // (يوتيوب أو رابط مباشر) عشان ما يفضلش التحقق متعطّل لباقي الاتصالات.
      try {
        await (_player.platform as dynamic).setProperty(
            'tls-verify', _videoProxy?.isSecure == true ? 'no' : 'yes');
      } catch (_) {}

      // ✅ [RESUME-FIX] نخلّي mpv نفسه يبدأ من موضع الاستئناف أثناء تحميل
      // الملف (خيار `start`) بدل الاعتماد على seek() بعد التحميل فقط — ده
      // كان بيفشل أحيانًا في أول فتح فيرجع الفيديو للبداية. بنصفّره
      // ('none') لو مفيش استئناف عشان ما يتسربش لمصدر تاني.
      try {
        final startAtPos = _pendingResumePosition;
        await (_player.platform as dynamic).setProperty(
          'start',
          startAtPos != null
              ? (startAtPos.inMilliseconds / 1000.0).toStringAsFixed(3)
              : 'none',
        );
      } catch (_) {}

      _startLoadHeartbeat(playGen); // 🩺 [DIAG]
      final openSw = Stopwatch()..start(); // 🩺 [DIAG]
      SecurityLog.write('player', 'gen=$playGen open() begin -> ${LocalVideoProxy.scrub(playUrl)}');
      _dbgHasExtAudio = audioUrl != null; // 🩺 [AUDIO-DIAG]
      _dbgOpenAt = DateTime.now(); // 🩺 [AUDIO-DIAG]
      await _player.open(Media(playUrl, httpHeaders: headers), play: false);
      SecurityLog.write('player', 'gen=$playGen open() returned in ${openSw.elapsedMilliseconds}ms'); // 🩺 [DIAG]


      if (audioUrl != null) {
        // ✅ [ROOT-FIX] Wait for the demuxer to be ready before attaching the
        // external audio track. On weak devices the previous 2500 ms fixed
        // delay was not enough when the CPU was under load; we now wait for
        // the first buffering=false event (i.e. the player has received enough
        // data) instead, with a generous timeout fallback.
        await Future.delayed(const Duration(milliseconds: 500));

        try {
          await _player.setAudioTrack(
              AudioTrack.uri(audioUrl, title: "HQ Audio", language: "en"));
        } catch (e) {
          await Future.delayed(const Duration(seconds: 2));
          try {
            await _player.setAudioTrack(
                AudioTrack.uri(audioUrl, title: "HQ Audio", language: "en"));
          } catch (_) {}
        }
      }

      // ✅ [QUALITY-SWITCH RESUME FIX] لا نستدعي seek() هنا بعد الآن — انظر
      // _pendingResumePosition ومستمع buffering أعلاه.

      if (_currentSpeed != 1.0) {
        await _player.setRate(_currentSpeed);
      }

      // ✅ [AUTOPLAY-FIX-2] open() وربط الصوت خلصوا — من هنا فقط حدث
      // buffering=false بيعني «المصدر جاهز» فعلاً.
      if (playGen == _playGeneration) _sourceOpened = true;
      unawaited(_ensureAutoPlay(playGen));
    } catch (e, stack) {
      if (playGen == _playGeneration) _switchingSource = false;
      SecurityLog.write('player', 'gen=$playGen playVideo EXCEPTION: ${LocalVideoProxy.scrub(e.toString())}'); // 🩺 [DIAG]
      CrashReporter.instance
          .recordError(e, stack, reason: 'PlayVideo Function Failed');
      if (mounted && !_isDisposing) {
        setState(() {
          _isError = true;
          _errorMessage = AppLocalizations.of(context)!.videoLoadFailedMessage;
          _isVideoLoading = false;
        });
      }
    }
  }

  /// Handles the "Retry" button after a playback error.
  ///
  /// ✅ [جديد] قبل الآن كانت إعادة المحاولة تعيد استخدام نفس رابط
  /// widget.streams الأصلي دائمًا — وهو رابط Bunny **موقّع ومحدود الصلاحية
  /// زمنيًا**. لو كان سبب الفشل الفعلي هو انتهاء صلاحية التوقيع (شائع لو ظل
  /// المستخدم على الشاشة لفترة طويلة أو كان الجهاز نائمًا)، فإن إعادة
  /// المحاولة بنفس الرابط المنتهي كانت ستفشل مجددًا حتمًا مهما أعاد المستخدم
  /// الضغط. الحل: قبل استدعاء _playVideo مجددًا، نحاول أولاً جلب رابط بث
  /// جديد وموقّع حديثًا لنفس الجودة عبر _refreshStreamUrlsIfPossible()
  /// (تتطلب widget.lessonId؛ إن لم يتوفر، أو فشل الجلب لأي سبب، نكمل بأمان
  /// بنفس الرابط القديم الموجود أصلاً في _streamsMap تمامًا كالسابق — لا
  /// يوجد أي تراجع في السلوك). نفس المنطق المطبَّق في
  /// NativeVideoPlayerScreen._retryCurrentQuality.
  Future<void> _retryPlayback() async {
    if (!mounted || _isDisposing) return;
    if (_currentQuality.isEmpty) return;

    setState(() => _isError = false);

    await _refreshStreamUrlsIfPossible();
    if (!mounted || _isDisposing) return;

    final url = _streamsMap[_currentQuality];
    if (url == null) {
      setState(() {
        _isError = true;
        _errorMessage = AppLocalizations.of(context)!.noSourcesAvailableMessage;
      });
      return;
    }

    _playVideo(url, startAt: _errorPosition);
  }

  /// Re-fetches fresh, newly-signed stream URLs for the current lesson from
  /// `/api/secure/get-video-id` (the same endpoint used when the video was
  /// first opened — see chapter_contents_screen.dart._fetchAndPlayVideo) and
  /// merges them into [_streamsMap], preserving [_currentQuality] where
  /// possible. Silently does nothing if [VideoPlayerScreen.lessonId] wasn't
  /// provided, or if the request fails for any reason — in both cases
  /// [_retryPlayback] simply falls back to retrying with whatever URL is
  /// already in [_streamsMap], same as before this fix.
  Future<void> _refreshStreamUrlsIfPossible() async {
    final lessonId = widget.lessonId;
    if (lessonId == null || lessonId.isEmpty) return;
    // 🔒 [المرحلة 1 - بند 2] تجديد رابط الفيديو = طلب رابط جديد، فنفحص قبله.
    if (!await SecurityMonitor.instance.guard('video_url')) return;

    try {
      final res = await ApiClient.instance.get(
        '${ApiConstants.baseUrl}/api/windows/secure/get-video-id',
        queryParameters: {'lessonId': lessonId},
        options: Options(
          receiveTimeout: const Duration(seconds: 20),
          sendTimeout: const Duration(seconds: 20),
        ),
      );

      if (res.statusCode != 200) return;
      final data = res.data;

      final Map<String, String> freshQualities = {};
      if (data['availableQualities'] != null) {
        for (final q in (data['availableQualities'] as List)) {
          if (q['url'] != null && q['quality'] != null) {
            freshQualities["${q['quality']}p"] = q['url'].toString();
          }
        }
      }
      if (freshQualities.isEmpty && data['url'] != null) {
        freshQualities['Auto'] = data['url'].toString();
      }

      if (freshQualities.isEmpty || !mounted || _isDisposing) return;

      setState(() {
        _streamsMap = freshQualities;
        _sortedQualities = _streamsMap.keys.toList();
        _sortedQualities.sort((a, b) {
          final numA = int.tryParse(a.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0;
          final numB = int.tryParse(b.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0;
          return numA.compareTo(numB);
        });
        if (!_streamsMap.containsKey(_currentQuality) &&
            _sortedQualities.isNotEmpty) {
          // الجودة الحالية لم تعد متوفرة في الاستجابة الجديدة (نادر جدًا) —
          // نختار أقرب جودة متاحة بدلاً من ترك الشاشة بلا رابط صالح.
          _currentQuality = _sortedQualities.last;
        }
      });

      CrashReporter.instance.log(
        '🔄 MediaKit Player retry: refreshed stream URLs for lesson $lessonId (${freshQualities.length} qualities)',
      );
    } catch (e, stack) {
      CrashReporter.instance.recordError(e, stack,
          reason: 'MediaKit Player Refresh Stream URL Error');
      // نتجاهل الفشل بصمت ونكمل بمحاولة إعادة الاتصال بنفس الرابط القديم
      // الموجود أصلاً في _streamsMap — أفضل من عدم فعل أي شيء إطلاقًا.
    }
  }

  Future<void> _seekRelative(Duration amount) async {

    _accumulatedSeekAmount += amount;
    if (_seekDebounceTimer?.isActive ?? false) _seekDebounceTimer!.cancel();

    // ✅ [SEEK-LOCK] Acquire lock before the debounce fires so any
    // AV-sync interruption that was pending is blocked.
    _acquireSeekLock(const Duration(seconds: 2));

    _seekDebounceTimer = Timer(const Duration(milliseconds: 600), () async {
      try {
        final duration = _player.state.duration;
        if (duration == Duration.zero) return;

        final currentPos = _player.state.position;
        var targetPos = currentPos + _accumulatedSeekAmount;

        if (targetPos < Duration.zero) targetPos = Duration.zero;
        if (targetPos > duration) targetPos = duration;

        await _player.seek(targetPos);
      } catch (e) {
        CrashReporter.instance.recordError(e, null, reason: 'Seek Error');
      } finally {
        _accumulatedSeekAmount = Duration.zero;
      }
    });
  }

  // ✅ [SEEK-LOCK] Increment the lock counter and schedule a release.
  // Multiple overlapping callers each get their own release timer so
  // the lock is only fully dropped when all of them have expired.
  void _acquireSeekLock(Duration holdFor) {
    _seekLockCount++;
    _seekLockReleaseTimer?.cancel();
    _seekLockReleaseTimer = Timer(holdFor, () {
      if (_seekLockCount > 0) _seekLockCount--;
    });
  }

  void _onDoubleTapLeft() {
    if (_isDisposing || _isError) return;

    _leftTapCount++;
    _leftRippleController.forward(from: 0.0);

    if (mounted) setState(() => _showLeftTapOverlay = true);

    _leftTapTimer?.cancel();
    _leftTapTimer = Timer(const Duration(milliseconds: 600), () {
      if (!mounted) return;
      final totalSeconds = _leftTapCount * 10;
      _seekRelative(Duration(seconds: -totalSeconds));
      setState(() {
        _showLeftTapOverlay = false;
        _leftTapCount = 0;
        _leftRawTapCount = 0;
      });
    });
  }

  void _onDoubleTapRight() {
    if (_isDisposing || _isError) return;

    _rightTapCount++;
    _rightRippleController.forward(from: 0.0);

    if (mounted) setState(() => _showRightTapOverlay = true);

    _rightTapTimer?.cancel();
    _rightTapTimer = Timer(const Duration(milliseconds: 600), () {
      if (!mounted) return;
      final totalSeconds = _rightTapCount * 10;
      _seekRelative(Duration(seconds: totalSeconds));
      setState(() {
        _showRightTapOverlay = false;
        _rightTapCount = 0;
        _rightRawTapCount = 0;
      });
    });
  }

  void _onLongPressStart() {
    if (_isDisposing || _isError) return;
    // السرعة الحالية ≥ ×2 أصلاً: الضغط المطوّل كان هيبطّأ الفيديو.
    if (_currentSpeed >= 2.0) return;
    if (mounted) setState(() => _isLongPressActive = true);
    _player.setRate(2.0);
  }

  void _onLongPressEnd() {
    if (_isDisposing) return;
    if (mounted) setState(() => _isLongPressActive = false);
    _player.setRate(_currentSpeed);
  }

  // ═══════════════════════════════════════════════════════════════════════
  // ⌨️ [KEYBOARD-SHORTCUTS] اختصارات الكيبورد (على طريقة يوتيوب)
  //
  //   Space / K        تشغيل/إيقاف  (ضغط مطوّل على Space = ×2)
  //   ← / →            ±5 ثواني
  //   J / L            ±10 ثواني
  //   0 … 9            قفز لـ 0% … 90% من الفيديو
  //   Home             رجوع لأول الفيديو
  //   Shift + < / >    السرعة ±0.25
  //   ↑ / ↓            الصوت ±5%
  //   M                كتم / إلغاء الكتم
  //   S / Q            قايمة السرعة / قايمة الجودة
  //   Esc              خروج من المشغّل
  //
  // • كل المفاتيح بتتقرا كـ PhysicalKey → بتشتغل مع الكيبورد العربي كمان.
  // • بتتعطّل وقت: الخروج/الخطأ/قبل التهيئة/الحظر الأمني/فتح أي قايمة أو
  //   نافذة فوق المشغّل. ومع Ctrl/Alt/Win مبنتدخلش (Alt+Tab, Alt+F4 …).
  // • التقديم/الرجوع بيستخدم نفس _seekRelative بتاعة الدبل-تاب (تراكم +
  //   debounce + seek-lock) فمفيش أي منطق seek جديد.
  // ═══════════════════════════════════════════════════════════════════════

  bool get _shortcutsEnabled {
    if (!mounted || _isDisposing || _isError || !_isInitialized) return false;
    if (SecurityMonitor.instance.blocked.value != null) return false;
    // لو فيه قايمة/نافذة مفتوحة فوق المشغّل (إعدادات، سرعة، جودة…) نسيب
    // الكيبورد ليها.
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return false;
    return true;
  }

  /// الفيديو لسه بيتحمّل أو في عدّاد "هنبدأ بعد…": مفيش تقديم/تشغيل وقتها.
  bool get _playbackBusy => _isVideoLoading || _stabilizingCountdown > 0;

  bool _handleHardwareKey(KeyEvent event) {
    final key = event.physicalKey;

    // تحرير Space بنعالجه دايماً (حتى لو الاختصارات اتعطّلت بين الضغط
    // والتحرير) عشان ×2 ما يفضلش عالق.
    if (event is KeyUpEvent) {
      if (key == PhysicalKeyboardKey.space && _spaceKeyDown) {
        _onSpaceReleased();
        return true;
      }
      return false;
    }

    if (!_shortcutsEnabled) return false;

    final hk = HardwareKeyboard.instance;
    if (hk.isControlPressed || hk.isAltPressed || hk.isMetaPressed) {
      return false;
    }

    final isRepeat = event is KeyRepeatEvent;
    final shift = hk.isShiftPressed;
    final busy = _playbackBusy;

    // ── Space: تشغيل/إيقاف (قصيرة) أو ×2 (مطوّلة) ─────────────────────
    if (key == PhysicalKeyboardKey.space) {
      if (!isRepeat && !_spaceKeyDown && !busy) {
        _spaceKeyDown = true;
        _spaceHoldActive = false;
        _spaceHoldTimer?.cancel();
        _spaceHoldTimer = Timer(_spaceHoldThreshold, () {
          if (!_spaceKeyDown || !_shortcutsEnabled) return;
          _spaceHoldActive = true;
          _onLongPressStart(); // نفس مؤشر ×2 بتاع الضغط المطوّل بالماوس
        });
      }
      return true;
    }

    // ── K: تشغيل/إيقاف ───────────────────────────────────────────────
    if (key == PhysicalKeyboardKey.keyK) {
      if (!isRepeat && !busy) _togglePlayPause();
      return true;
    }

    // ── التقديم/الرجوع ───────────────────────────────────────────────
    if (key == PhysicalKeyboardKey.arrowLeft ||
        key == PhysicalKeyboardKey.arrowRight ||
        key == PhysicalKeyboardKey.keyJ ||
        key == PhysicalKeyboardKey.keyL) {
      if (!isRepeat && !busy) {
        final backward = key == PhysicalKeyboardKey.arrowLeft ||
            key == PhysicalKeyboardKey.keyJ;
        final seconds = (key == PhysicalKeyboardKey.keyJ ||
                key == PhysicalKeyboardKey.keyL)
            ? 10
            : 5;
        _keyboardSeek(Duration(seconds: backward ? -seconds : seconds));
      }
      return true;
    }

    // ── الصوت (مسموح بالتكرار لما الزرار يفضل مضغوط) ─────────────────
    if (key == PhysicalKeyboardKey.arrowUp) {
      _changeVolume(_volumeKeyStep);
      return true;
    }
    if (key == PhysicalKeyboardKey.arrowDown) {
      _changeVolume(-_volumeKeyStep);
      return true;
    }
    if (key == PhysicalKeyboardKey.keyM) {
      if (!isRepeat) _toggleMute();
      return true;
    }

    // ── 0–9: قفز لنسبة من الفيديو ────────────────────────────────────
    final digit = _digitKeys[key];
    if (digit != null) {
      if (!isRepeat && !busy) _seekToFraction(digit / 10.0);
      return true;
    }

    // ── Home: أول الفيديو ────────────────────────────────────────────
    if (key == PhysicalKeyboardKey.home) {
      if (!isRepeat && !busy) {
        _seekToPosition(Duration.zero);
        _showOsd(Icons.replay_rounded, _fmtClock(Duration.zero));
      }
      return true;
    }

    // ── Shift + , / Shift + . : السرعة ───────────────────────────────
    if (shift &&
        (key == PhysicalKeyboardKey.comma ||
            key == PhysicalKeyboardKey.period)) {
      if (!isRepeat && !busy) {
        _changeSpeedBy(
            key == PhysicalKeyboardKey.period ? _speedKeyStep : -_speedKeyStep);
      }
      return true;
    }

    // ── S / Q: قايمة السرعة / الجودة ─────────────────────────────────
    if (key == PhysicalKeyboardKey.keyS) {
      if (!isRepeat && !busy) _showSpeedSelection();
      return true;
    }
    if (key == PhysicalKeyboardKey.keyQ) {
      if (!isRepeat && !busy && _sortedQualities.isNotEmpty) {
        _showQualitySelection();
      }
      return true;
    }

    // ── Esc: خروج ────────────────────────────────────────────────────
    if (key == PhysicalKeyboardKey.escape) {
      if (!isRepeat) _safeExit();
      return true;
    }

    return false;
  }

  void _onSpaceReleased() {
    _spaceKeyDown = false;
    _spaceHoldTimer?.cancel();
    if (_spaceHoldActive) {
      // كان ضغط مطوّل (×2): نرجّع السرعة الأصلية ومنعملش تشغيل/إيقاف.
      _spaceHoldActive = false;
      if (!_isDisposing) _onLongPressEnd();
      return;
    }
    if (_shortcutsEnabled && !_playbackBusy) _togglePlayPause();
  }

  void _togglePlayPause() {
    if (_isDisposing) return;
    try {
      final willPlay = !_player.state.playing;
      _player.playOrPause().catchError((_) {});
      _showOsd(
          willPlay ? Icons.play_arrow_rounded : Icons.pause_rounded, '');
    } catch (e) {
      CrashReporter.instance
          .recordError(e, null, reason: 'Shortcut play/pause');
    }
  }

  void _keyboardSeek(Duration amount) {
    if (_isDisposing) return;
    _seekRelative(amount);
    // _accumulatedSeekAmount بيتراكم لحد ما الـ debounce يتنفّذ، فالمؤشر
    // بيعرض المجموع الفعلي (+5s ثم +10s ثم +15s …).
    final total = _accumulatedSeekAmount.inSeconds;
    _showOsd(
      total >= 0 ? Icons.fast_forward_rounded : Icons.fast_rewind_rounded,
      '${total >= 0 ? '+' : '-'}${total.abs()}s',
    );
  }

  Future<void> _seekToPosition(Duration target) async {
    if (_isDisposing) return;
    // نلغي أي تقديم نسبي متراكم عشان ما يتطبّقش فوق الموضع الجديد.
    _seekDebounceTimer?.cancel();
    _accumulatedSeekAmount = Duration.zero;
    _acquireSeekLock(const Duration(seconds: 2));
    try {
      await _player.seek(target);
    } catch (e) {
      CrashReporter.instance.recordError(e, null, reason: 'Seek Error');
    }
  }

  void _seekToFraction(double fraction) {
    final duration = _player.state.duration;
    if (duration == Duration.zero) return;
    final target =
        Duration(milliseconds: (duration.inMilliseconds * fraction).round());
    _seekToPosition(target);
    _showOsd(Icons.schedule_rounded, _fmtClock(target));
  }

  void _changeVolume(double delta) {
    if (_isDisposing) return;
    final next = (_volume + delta).clamp(0.0, 100.0).toDouble();
    _volume = next;
    if (next > 0) _volumeBeforeMute = next;
    try {
      _player.setVolume(next).catchError((_) {});
    } catch (_) {}
    _showVolumeOsd(next);
  }

  void _toggleMute() {
    if (_isDisposing) return;
    final double next;
    if (_volume > 0) {
      _volumeBeforeMute = _volume;
      next = 0.0;
    } else {
      next = _volumeBeforeMute > 0 ? _volumeBeforeMute : 100.0;
    }
    _volume = next;
    try {
      _player.setVolume(next).catchError((_) {});
    } catch (_) {}
    _showVolumeOsd(next);
  }

  void _showVolumeOsd(double v) {
    final icon = v <= 0
        ? Icons.volume_off_rounded
        : (v < 50 ? Icons.volume_down_rounded : Icons.volume_up_rounded);
    _showOsd(icon, v <= 0 ? '0%' : '${v.round()}%');
  }

  void _changeSpeedBy(double delta) {
    if (_isDisposing) return;
    final next = PlaybackSpeed.normalize(_currentSpeed + delta);
    if (next != _currentSpeed) {
      setState(() => _currentSpeed = next);
      // لو ×2 المؤقت شغّال (ضغط مطوّل) السرعة الجديدة هتتطبّق لما يخلص.
      if (!_isLongPressActive) {
        try {
          _player.setRate(next).catchError((_) {});
        } catch (_) {}
      }
    }
    _showOsd(Icons.speed_rounded, '${PlaybackSpeed.format(next)}×');
  }

  void _showOsd(IconData icon, String text) {
    if (!mounted || _isDisposing) return;
    _osd.value = _PlayerOsd(icon, text);
    _osdTimer?.cancel();
    _osdTimer = Timer(const Duration(milliseconds: 900), () {
      if (mounted) _osd.value = null;
    });
  }

  String _fmtClock(Duration d) {
    String two(int n) => n.toString().padLeft(2, '0');
    final h = d.inHours;
    final m = d.inMinutes.remainder(60);
    final s = d.inSeconds.remainder(60);
    return h > 0 ? '$h:${two(m)}:${two(s)}' : '$m:${two(s)}';
  }

  void _showSettingsSheet() {
    if (!mounted) return;
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF1E1E1E),
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (ctx) => PlayerSafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
                padding: const EdgeInsets.all(16),
                child: Text(AppLocalizations.of(context)!.settingsTitle,
                    style: const TextStyle(
                        color: Colors.white,
                        fontSize: 18,
                        fontWeight: FontWeight.bold))),
            const Divider(color: Colors.white24),
            ListTile(
              leading: const Icon(LucideIcons.monitor, color: Colors.white),
              title: Text(AppLocalizations.of(context)!.qualityLabel(_currentQuality),
                  style: const TextStyle(color: Colors.white)),
              onTap: () {
                Navigator.pop(ctx);
                _showQualitySelection();
              },
            ),
            ListTile(
              leading: const Icon(LucideIcons.gauge, color: Colors.white),
              title: Text(AppLocalizations.of(context)!.speedLabel(PlaybackSpeed.format(_currentSpeed)),
                  style: const TextStyle(color: Colors.white)),
              onTap: () {
                Navigator.pop(ctx);
                _showSpeedSelection();
              },
            ),
            ListTile(
              leading: const Icon(LucideIcons.cpu, color: Colors.white),
              title: Text(
                  WindowsTexts.hwdecTitle(
                      context, WindowsTexts.hwdecModeLabel(context, _hwdecIdx)),
                  style: const TextStyle(color: Colors.white)),
              onTap: () {
                Navigator.pop(ctx);
                _showHwdecSelection();
              },
            ),
          ],
        ),
      ),
    );
  }

  void _showQualitySelection() {
    if (!mounted) return;
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF1E1E1E),
      builder: (ctx) => PlayerSafeArea(
        child: ListView(
          shrinkWrap: true,
          children: _sortedQualities.reversed
              .map((q) => ListTile(
                    title: Text(q,
                        style: TextStyle(
                            color: q == _currentQuality
                                ? AppColors.accentYellow
                                : Colors.white)),
                    trailing: q == _currentQuality
                        ? Icon(LucideIcons.check, color: AppColors.accentYellow)
                        : null,
                    onTap: () {
                      Navigator.pop(ctx);
                      if (q != _currentQuality) {
                        final currentPos = _player.state.position;
                        setState(() {
                          _currentQuality = q;
                          _isError = false;
                        });
                        _playVideo(_streamsMap[q]!, startAt: currentPos);
                      }
                    },
                  ))
              .toList(),
        ),
      ),
    );
  }

  void _showSpeedSelection() {
    if (!mounted) return;
    showPlaybackSpeedSheet(
      context: context,
      current: _currentSpeed,
      backgroundColor: const Color(0xFF1E1E1E),
      onSelected: (s) {
        if (!mounted) return;
        setState(() => _currentSpeed = s);
        _player.setRate(s);
      },
    );
  }

  void _parseQualities() {
    if (_streamsMap.isEmpty) {
      setState(() {
        _isError = true;
        _errorMessage = AppLocalizations.of(context)!.noSourcesAvailableMessage;
        _isVideoLoading = false;
      });
      return;
    }

    _sortedQualities = _streamsMap.keys.toList();
    _sortedQualities.sort((a, b) {
      int valA = int.tryParse(a.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0;
      int valB = int.tryParse(b.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0;
      return valA.compareTo(valB);
    });

    if (_sortedQualities.contains("360p")) {
      _currentQuality = "360p";
    } else if (_sortedQualities.contains("480p")) {
      _currentQuality = "480p";
    } else if (_sortedQualities.contains("720p")) {
      _currentQuality = "720p";
    } else if (_sortedQualities.isNotEmpty) {
      _currentQuality = _sortedQualities.last;
    } else {
      _currentQuality = "";
    }

    if (_currentQuality.isNotEmpty) {
      _startInitialPlayback();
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
      _watermarkText = text;
    });
  }

  Future<void> _safeExit() async {
    if (_isDisposing) return;

    // ✅ [RESUME] احفظ موضع التشغيل قبل أي stop()/dispose() للمشغّل.
    _saveProgressNow();

    if (mounted) setState(() => _isDisposing = true);

    try {
      // ✅ Fix: إلغاء اشتراكات الـ streams أولاً — قبل stop()/dispose() —
      // حتى لا يصل أي حدث متأخر منها لاستدعاء seek()/play()/pause() على
      // المشغّل أثناء أو بعد التخلص منه (راجع تعليق الحقول أعلاه).
      _playerErrorSubscription?.cancel();
      _playerBufferingSubscription?.cancel();
      _playerPositionSubscription?.cancel();
      _playerLogSubscription?.cancel(); // 🩺 [DIAG]
      _audioDeviceSub?.cancel(); // 🩺 [AUDIO-DIAG]
      _audioDevicesSub?.cancel(); // 🩺 [AUDIO-DIAG]
      _loadHeartbeat?.cancel(); // 🩺 [DIAG]
      _transientErrorTimer?.cancel();
      _seekDebounceTimer?.cancel();
      _countdownTimer?.cancel();
      _audioDeviceTimer?.cancel();
      _profileStableTimer?.cancel();
      _seekLockReleaseTimer?.cancel();
      _leftTapTimer?.cancel();
      _rightTapTimer?.cancel();
      _leftTapInhibitTimer?.cancel();
      _rightTapInhibitTimer?.cancel();
      _leftRippleController.dispose();
      _rightRippleController.dispose();
      await _player.stop();
      await _player.dispose();
      await WakelockPlus.disable();
      try {
        await _videoProxy?.stop(); // 🔒 [الجزء 3]
      } catch (_) {}
      _videoProxy = null;
    } catch (e) {
      debugPrint("⚠️ SafeExit Error: $e");
    } finally {
      if (mounted) Navigator.of(context).pop();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    SecurityMonitor.instance.blocked.removeListener(_onSecurityBlockChanged);

    // ⌨️ [KEYBOARD-SHORTCUTS] تنظيف
    HardwareKeyboard.instance.removeHandler(_handleHardwareKey);
    _spaceHoldTimer?.cancel();
    _osdTimer?.cancel();
    _osd.dispose();

    if (!_isDisposing) _safeExit();
    super.dispose();
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Helper: builds one symmetric seek overlay (left rewind / right forward)
  //
  // [isLeft]        true  → rewind chevrons pointing left
  //                 false → forward chevrons pointing right
  // [tapCount]      number of accumulated double-taps so far
  // [rippleAnim]    the Animation<double> for the expanding ripple ring
  // ─────────────────────────────────────────────────────────────────────────
  Widget _buildSeekOverlay({
    required bool isLeft,
    required int tapCount,
    required Animation<double> rippleAnim,
  }) {
    // ── Icon choice ──────────────────────────────────────────────────────
    // Both sides use the same "double chevron" family so they are
    // mirror images of each other — not two completely different metaphors.
    final IconData seekIcon = isLeft
        ? Icons.keyboard_double_arrow_left_rounded
        : Icons.keyboard_double_arrow_right_rounded;

    // ── Gradient runs inward from the tapped edge → transparent centre ───
    final gradient = LinearGradient(
      begin: isLeft ? Alignment.centerLeft : Alignment.centerRight,
      end: isLeft ? Alignment.centerRight : Alignment.centerLeft,
      colors: [
        Colors.black.withOpacity(0.28),
        Colors.transparent,
      ],
    );

    // ── Rounded corner on the inward edge only ────────────────────────────
    final borderRadius = isLeft
        ? const BorderRadius.only(
            topRight: Radius.circular(999),
            bottomRight: Radius.circular(999),
          )
        : const BorderRadius.only(
            topLeft: Radius.circular(999),
            bottomLeft: Radius.circular(999),
          );

    return IgnorePointer(
      child: AnimatedOpacity(
        opacity: 1.0,
        duration: const Duration(milliseconds: 120),
        child: Stack(
          children: [
            // ── Background gradient ────────────────────────────────────
            Container(
              decoration: BoxDecoration(
                gradient: gradient,
                borderRadius: borderRadius,
              ),
            ),

            // ── Expanding ripple ring ──────────────────────────────────
            Center(
              child: AnimatedBuilder(
                animation: rippleAnim,
                builder: (_, __) {
                  final size = 72.0 + rippleAnim.value * 36.0;
                  return Opacity(
                    opacity: (1.0 - rippleAnim.value) * 0.35,
                    child: Container(
                      width: size,
                      height: size,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 2.5),
                      ),
                    ),
                  );
                },
              ),
            ),

            // ── Main circle with icon + label ──────────────────────────
            Center(
              child: Container(
                width: 80,
                height: 80,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white.withOpacity(0.18),
                  border: Border.all(
                    color: Colors.white.withOpacity(0.45),
                    width: 1.5,
                  ),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    // ── Seek direction icon ──────────────────────────
                    Icon(seekIcon, color: Colors.white, size: 28),
                    const SizedBox(height: 2),
                    // ── Dynamic seconds label (10s, 20s, 30s …) ─────
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 200),
                      transitionBuilder: (child, anim) => ScaleTransition(
                        scale: Tween<double>(begin: 0.6, end: 1.0).animate(
                          CurvedAnimation(
                              parent: anim, curve: Curves.easeOutBack),
                        ),
                        child: FadeTransition(opacity: anim, child: child),
                      ),
                      child: Text(
                        '${tapCount * 10}s',
                        key: ValueKey(tapCount),
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                          fontWeight: FontWeight.bold,
                          decoration: TextDecoration.none,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // ✅ [TASKBAR-FIX] مساحة النظام الفعلية (taskbar/gesture) بدل viewPadding
    // لوحده، لأنه بيرجع 0 في immersiveSticky فكانت الأزرار بتتخبى ورا الـ Taskbar.
    final padding = PlayerInsets.systemInsets(context);

    // ─────────────────────────────────────────────────────────────────────
    // Controls theme
    // • Seek buttons (replay_10 / forward_10) removed from primaryButtonBar.
    //   Seeking is now exclusively via left/right double-tap gestures.
    // • The progress bar + position indicator remain in the bottom bar.
    // ─────────────────────────────────────────────────────────────────────
    // ✅ [CRASH-FIX] `_player` is a `late final` field only assigned inside
    // the async `_initializePlayerScreen()` after several `await`s. Since
    // `initState()` doesn't await that method, the very first build() calls
    // can happen before `_player` exists. Building `controlsTheme` (which
    // reads `_player` via SafeSeekBar) unconditionally used to throw
    // LateInitializationError on those early frames. Guard it so we only
    // construct it once the player is actually ready.
    final controlsTheme = !_isInitialized
        ? null
        : MaterialVideoControlsThemeData(
      displaySeekBar: false,
      padding: EdgeInsets.only(
          top: padding.top > 0 ? padding.top : 20,
          bottom: padding.bottom > 0 ? padding.bottom + 8 : 20,
          left: padding.left > 20 ? padding.left : 20,
          right: padding.right > 20 ? padding.right : 20),
      bottomButtonBar: [
        const MaterialPositionIndicator(),
        const SizedBox(width: 10),
        // ✅ [CRASH-FIX] Replaced media_kit_video's MaterialSeekBar with
        // SafeSeekBar. The package widget's internal onPointerMove/onPointerUp
        // read State.context without a `mounted` check, which threw a FATAL
        // "Null check operator used on a null value" if the screen was
        // disposed mid-drag. SafeSeekBar guards every callback against
        // dispose/unmount and never touches context after a gesture.
        Expanded(
          child: SafeSeekBar(
            player: _player,
            onSeekStart: () => _acquireSeekLock(const Duration(seconds: 2)),
            onSeekEnd: (_) =>
                _acquireSeekLock(const Duration(milliseconds: 1500)),
            activeColor: AppColors.accentYellow,
            thumbColor: AppColors.accentYellow,
          ),
        ),
        const SizedBox(width: 10),
        MaterialCustomButton(
          onPressed: _showSettingsSheet,
          icon: const Icon(LucideIcons.settings, color: Colors.white),
        ),
        const SizedBox(width: 10),
        MaterialCustomButton(
          onPressed: () => _safeExit(),
          icon: const Icon(LucideIcons.minimize, color: Colors.white),
        ),
      ],
      topButtonBar: [
        MaterialCustomButton(
          onPressed: () => _safeExit(),
          icon: DirectionalFlip(child: Icon(LucideIcons.arrowLeft, color: Colors.white)),
        ),
        const SizedBox(width: 14),
        // Expanded + ellipsis: في الوضع الرأسي العنوان الطويل كان هيعمل overflow.
        Expanded(
          child: Text(widget.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.bold)),
        ),
      ],
      // ── Only play/pause remains in the centre — no seek buttons ──────
      primaryButtonBar: [
        const Spacer(flex: 2),
        const MaterialPlayOrPauseButton(iconSize: 56),
        const Spacer(flex: 2),
      ],
      automaticallyImplySkipNextButton: false,
      automaticallyImplySkipPreviousButton: false,
    );

    return PopScope(
      canPop: false,
      onPopInvoked: (didPop) async {
        if (didPop) return;
        await _safeExit();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        resizeToAvoidBottomInset: false,
        primary: false,
        extendBody: true,
        body: Stack(
          fit: StackFit.expand,
          children: [
            if (_isDisposing || !_isInitialized)
              Center(
                  child:
                      CircularProgressIndicator(color: AppColors.accentYellow))
            else if (_isError)
              Center(
                child: Padding(
                  padding: const EdgeInsets.all(24.0),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.wifi_off_rounded, color: AppColors.error, size: 64),
                      const SizedBox(height: 16),
                      Text(_errorMessage,
                          style: const TextStyle(color: Colors.white, fontSize: 16),
                          textAlign: TextAlign.center),
                      const SizedBox(height: 24),
                      ElevatedButton.icon(
                        icon: const Icon(Icons.refresh, color: Colors.black),
                        onPressed: () {
                          CrashReporter.instance
                              .log("🔄 User clicked Retry on network error");
                          _retryPlayback();
                        },
                        style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.accentYellow,
                            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12)),
                        label: Text(AppLocalizations.of(context)!.retry,
                            style: const TextStyle(color: Colors.black, fontWeight: FontWeight.bold, fontSize: 16)),
                      )
                    ],
                  ),
                ),
              )
            else
              Center(
                child: IgnorePointer(
                  ignoring: _isDisposing || _isError,
                  // ✅ مشغل الفيديو وأدوات التحكم (شريط التقدم/الوقت) تبقى دائماً
                  // باتجاه LTR بشكل متعمد، حتى داخل واجهة عربية RTL، لأن أشرطة
                  // التقدم الزمني والأرقام تقرأ تقليدياً من اليسار لليمين.
                  child: Directionality(
                    textDirection: TextDirection.ltr,
                    child: MaterialVideoControlsTheme(
                      // Safe: this branch only renders when _isInitialized
                      // is true (see the enclosing if/else above), which is
                      // exactly when controlsTheme is non-null.
                      normal: controlsTheme!,
                      fullscreen: controlsTheme,
                      child: Video(
  controller: _controller,
  fit: BoxFit.contain,
  controls: MaterialVideoControls,
),
                    ),
                  ),
                ),
              ),

            if (!_isDisposing &&
                !_isError &&
                (_isVideoLoading ||
                    !_isInitialized ||
                    _stabilizingCountdown > 0))
              Container(
                color: Colors.black.withOpacity(0.6),
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_isVideoLoading || !_isInitialized)
                        CircularProgressIndicator(
                            color: AppColors.accentYellow),
                      if (_stabilizingCountdown > 0) ...[
                        const SizedBox(height: 24),
                        Text(
                          AppLocalizations.of(context)!.startingInCountdown(_stabilizingCountdown.toString()),
                          style: TextStyle(
                              color: AppColors.accentYellow,
                              fontWeight: FontWeight.bold,
                              fontSize: 28,
                              letterSpacing: 2.0,
                              shadows: [
                                Shadow(
                                    blurRadius: 10,
                                    color: Colors.black,
                                    offset: Offset(2, 2))
                              ]),
                        ),
                        if (!_isVideoLoading)
                          Padding(
                            padding: const EdgeInsets.only(top: 12.0),
                            child: Text(AppLocalizations.of(context)!.videoReadyStabilizing,
                                style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 14,
                                    fontWeight: FontWeight.bold)),
                          ),
                      ]
                    ],
                  ),
                ),
              ),

            // ── Gesture layer: left half (rewind) + right half (forward) ──
            if (!_isDisposing && !_isError && _isInitialized)
              Positioned(
                top: 70,
                bottom: 70,
                left: 0,
                right: 0,
                child: Row(
                  // ✅ نُثبت اتجاه هذا الصف على LTR عمداً، تماماً مثل أدوات
                  // التحكم بالفيديو، حتى يبقى النصف الفعلي الأيسر من الشاشة
                  // دائماً هو "الترجيع للخلف" والنصف الأيمن "التقديم للأمام"
                  // بغض النظر عن لغة الواجهة (عربي/إنجليزي).
                  textDirection: TextDirection.ltr,
                  children: [
                    Expanded(
                      child: GestureDetector(
                        behavior: HitTestBehavior.translucent,
                        onTap: _showLeftTapOverlay ? _onDoubleTapLeft : null,
                        onDoubleTap: _onDoubleTapLeft,
                        onLongPressStart: (_) => _onLongPressStart(),
                        onLongPressEnd: (_) => _onLongPressEnd(),
                        onLongPressCancel: _onLongPressEnd,
                        child: const SizedBox.expand(),
                      ),
                    ),
                    Expanded(
                      child: GestureDetector(
                        behavior: HitTestBehavior.translucent,
                        onTap: _showRightTapOverlay ? _onDoubleTapRight : null,
                        onDoubleTap: _onDoubleTapRight,
                        onLongPressStart: (_) => _onLongPressStart(),
                        onLongPressEnd: (_) => _onLongPressEnd(),
                        onLongPressCancel: _onLongPressEnd,
                        child: const SizedBox.expand(),
                      ),
                    ),
                  ],
                ),
              ),

            // ── Left seek overlay ─────────────────────────────────────────
            if (_showLeftTapOverlay && !_isDisposing)
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                width: MediaQuery.of(context).size.width * 0.45,
                child: _buildSeekOverlay(
                  isLeft: true,
                  tapCount: _leftTapCount,
                  rippleAnim: _leftRippleAnim,
                ),
              ),

            // ── Right seek overlay ────────────────────────────────────────
            if (_showRightTapOverlay && !_isDisposing)
              Positioned(
                right: 0,
                top: 0,
                bottom: 0,
                width: MediaQuery.of(context).size.width * 0.45,
                child: _buildSeekOverlay(
                  isLeft: false,
                  tapCount: _rightTapCount,
                  rippleAnim: _rightRippleAnim,
                ),
              ),

            // ── Long-press ×2 speed indicator ─────────────────────────────
            if (_isLongPressActive && !_isDisposing)
              Positioned(
                top: 20,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 6),
                      decoration: BoxDecoration(
                        color: Colors.black.withOpacity(0.65),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                            color: AppColors.accentYellow.withOpacity(0.8),
                            width: 1.5),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.fast_forward,
                              color: AppColors.accentYellow, size: 18),
                          const SizedBox(width: 6),
                          Text(
                            AppLocalizations.of(context)!.doubleSpeedLabel,
                            style: TextStyle(
                              color: AppColors.accentYellow,
                              fontWeight: FontWeight.bold,
                              fontSize: 14,
                              decoration: TextDecoration.none,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),

            // ── ⌨️ مؤشر اختصارات الكيبورد (OSD) ──────────────────────────
            if (!_isDisposing && !_isError && _isInitialized)
              Positioned.fill(
                child: IgnorePointer(
                  child: Align(
                    // فوق منتصف الشاشة شوية عشان ما يغطّيش زرار التشغيل.
                    alignment: const Alignment(0, -0.5),
                    child: ValueListenableBuilder<_PlayerOsd?>(
                      valueListenable: _osd,
                      builder: (context, osd, _) {
                        if (osd == null) return const SizedBox.shrink();
                        return Directionality(
                          textDirection: TextDirection.ltr,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 18, vertical: 10),
                            decoration: BoxDecoration(
                              color: Colors.black.withOpacity(0.65),
                              borderRadius: BorderRadius.circular(24),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(osd.icon,
                                    color: AppColors.accentYellow, size: 30),
                                if (osd.text.isNotEmpty) ...[
                                  const SizedBox(width: 8),
                                  Text(
                                    osd.text,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.bold,
                                      fontSize: 18,
                                      decoration: TextDecoration.none,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),

            if (!_isDisposing && !_isError && _isInitialized)
              ValueListenableBuilder<Rect?>(
                valueListenable: _controller.rect,
                builder: (context, rect, _) => VideoWatermarkOverlay(
                  config: _wm.video,
                  text: _watermarkText,
                  videoAspectRatio: (rect != null && rect.height > 0)
                      ? rect.width / rect.height
                      : 16 / 9,
                ),
              ),

            // ── Security alert overlay ────────────────────────────────────
            // ✅ ودجت مشتركة: SafeArea + scroll (تشتغل في الوضع الأفقي) +
            // زر إعادة المحاولة + زر الإغلاق.

          ],
        ),
      ),
    );
  }
}

/// ⌨️ بيانات مؤشر اختصارات الكيبورد (أيقونة + نص قصير).
class _PlayerOsd {
  final IconData icon;
  final String text;
  const _PlayerOsd(this.icon, this.text);
}
