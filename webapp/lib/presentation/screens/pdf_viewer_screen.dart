import 'dart:io';
import 'dart:async';
import 'dart:math' as math;
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../../core/services/crash_reporter.dart'; // 🪟 بديل Crashlytics
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart' show CancelToken;

import '../../core/constants/app_colors.dart';
import '../../core/services/api_client.dart';
import '../../core/services/online_pdf_fetcher.dart';
import '../../core/services/watermark_repository.dart'; // 💧 إعدادات العلامة المائية (الكاش + النص)
import '../../core/services/windows_security/security_monitor.dart'; // 🔒 [الجزء 1]
import '../../data/models/watermark_config.dart';
import '../widgets/watermark/pdf_watermark_overlay.dart';
import '../../core/services/pdf_annotation_store.dart';
import '../../core/constants/api_constants.dart';

import '../../core/pdf_viewer/pdf_load_failure.dart';
import '../../core/pdf_viewer/pdf_layout_engine.dart';
import '../../core/pdf_viewer/pdf_zoom_policy.dart';

class PdfViewerScreen extends StatefulWidget {
  final String pdfId;
  final String title;

  /// 💧 إعدادات العلامة المائية من آخر جلب لمحتوى المادة (أونلاين). لو null
  /// (تشغيل أوفلاين مثلاً) نقرأ آخر نسخة محفوظة لـ [subjectId] — أو لمادة
  /// الملف المحمّل — ثم الافتراضي.
  final WatermarkConfig? watermark;
  final String? subjectId;

  const PdfViewerScreen({
    super.key,
    required this.pdfId,
    required this.title,
    this.watermark,
    this.subjectId,
  });

  @override
  State<PdfViewerScreen> createState() => _PdfViewerScreenState();
}

class _PdfViewerScreenState extends State<PdfViewerScreen>
    with WidgetsBindingObserver {
  // ── Fix: first-open stuck loading ──
  // _pdfController is declared nullable and only initialized inside _preparePdf()
  // so it is never attached to a PdfViewer until the document is ready.
  // A new UniqueKey + new controller are assigned together, guaranteeing a
  // completely fresh widget subtree on every open (including the very first one
  // after app launch where Flutter might otherwise reuse stale internal state).
  Key _viewerKey = UniqueKey();

  // Null until _preparePdf() succeeds; the build() method guards against null.
  PdfViewerController? _pdfController;
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  // --- متغيرات فك التشفير (بدون أي تغيير عن النسخة الأصلية) ---
  String? _sessionToken;

  // --- متغيرات العرض الأونلاين ---
  // Online mode: the PDF is downloaded into this buffer (via the pinned Dio
  // client) and handed to PDFium through an in-memory read callback, exactly
  // like offline mode does with SecureChunkReader. It is NEVER written to disk
  // (PdfViewer.uri would have made pdfrx cache a plaintext copy in temp).
  // Not zeroed on dispose on purpose: pdfrx releases the document
  // asynchronously and PDFium reading a wiped buffer mid-parse is what the
  // RebuildCrossRef crash note in _preparePdf is about. It is simply dropped
  // with this State once the document is gone.
  Uint8List? _onlineBytes;
  // Cancels the in-flight download when the user leaves the screen.
  CancelToken? _pdfDownloadCancel;
  // Last progress value shown, so setState runs once per percent, not per chunk.
  int _lastProgressTick = -1;

  bool _loading = true;
  String _loadingMessage = "جار التحقق من الملف...";
  // Why the document could not be opened (null = no error). Holds a sanitised,
  // user-safe message; the raw exception goes to Crashlytics only.
  PdfLoadFailure? _error;

  // ── Error reporting ────────────────────────────────────────────────────
  // pdfrx calls errorBannerBuilder from build() on EVERY rebuild while it is
  // in the error state. This remembers the exception already sent to
  // Crashlytics so one failure produces exactly one report.
  Object? _lastReportedViewerError;
  // 💧 العلامة المائية: الإعداد (من المدرس) + النص (phone/username/both)
  WatermarkConfig _wm = WatermarkConfig.defaults;
  String _watermarkText = '';

  // آخر صفحة مقروءة لكل ملف (استئناف القراءة).
  late PdfAnnotationStore _store;

  int _activePage = 0;
  int _totalPages = 0;

  // ── استئناف القراءة: آخر صفحة وقف عندها الطالب في هذا الملف ──
  // تُحمَّل في _preparePdf قبل بناء العارض، وتُحفظ (بتأخير قصير) عند كل
  // تغيّر للصفحة وعند مغادرة الشاشة/الذهاب للخلفية.
  int _resumePage = 1;
  bool _trackLastPage = false; // لا نحفظ قبل أن يستقر العارض على الصفحة المستعادة
  int _lastSavedPage = 0;
  Timer? _lastPageSaveTimer;

  void _scheduleLastPageSave() {
    _lastPageSaveTimer?.cancel();
    _lastPageSaveTimer =
        Timer(const Duration(milliseconds: 700), _flushLastPage);
  }

  Future<void> _flushLastPage() async {
    _lastPageSaveTimer?.cancel();
    final page = _activePage;
    if (!_trackLastPage || page <= 0 || page == _lastSavedPage) return;
    _lastSavedPage = page;
    try {
      await _store.saveLastPage(page);
    } catch (e) {
      debugPrint('saveLastPage failed: $e');
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 🔒 [الجزء 1] الحظر الأمني يقفل شاشة الـ PDF فعليًا (راجع الدالة تحت).
    SecurityMonitor.instance.blocked.addListener(_onSecurityBlockChanged);
    _sessionToken = _generateSecureToken();
    _store = PdfAnnotationStore(widget.pdfId);
    _initWatermarkText();
    _preparePdf();
  }

  /// 🔒 [الجزء 1] لما الحظر الأمني يشتغل نقفل شاشة الـ PDF، فيتم التخلص من
  /// المستند وبايتاته مع الـ State. بنستخدم removeRoute لو في حاجة تانية
  /// (dialog مثلًا) فوق الشاشة، عشان pop() العادي كان هيقفل الـ dialog بدل الشاشة.
  void _onSecurityBlockChanged() {
    if (SecurityMonitor.instance.blocked.value == null) return;
    if (!mounted) return;
    try {
      final route = ModalRoute.of(context);
      if (route == null) return;
      final navigator = Navigator.of(context);
      if (route.isCurrent) {
        navigator.pop();
      } else {
        navigator.removeRoute(route);
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    SecurityMonitor.instance.blocked.removeListener(_onSecurityBlockChanged);
    WidgetsBinding.instance.removeObserver(this);
    // الحفظ المؤجّل لا يجوز أن يضيع عند مغادرة الشاشة.
    unawaited(_flushLastPage());
    _lastPageSaveTimer?.cancel();
    // Left the screen while the PDF was still downloading: stop the transfer
    // (no-op if it already finished).
    _pdfDownloadCancel?.cancel('screen closed');
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // التطبيق ذاهب للخلفية (قد يُقتل): ثبّت آخر صفحة مقروءة.
    if (state != AppLifecycleState.resumed) {
      unawaited(_flushLastPage());
    }
  }

  String _generateSecureToken() {
    final random = math.Random.secure();
    final values = List<int>.generate(32, (i) => random.nextInt(256));
    return base64Url.encode(values);
  }

  /// 💧 يحدد إعداد العلامة المائية (الممرّر ← كاش المادة ← الافتراضي) ونصها.
  Future<void> _initWatermarkText() async {
    final cfg = await WatermarkRepository.instance.resolve(
      passed: widget.watermark,
      subjectId: widget.subjectId,
    );
    final text = await WatermarkRepository.instance.resolveText(cfg.pdf.content);
    if (!mounted) return;
    setState(() {
      _wm = cfg;
      _watermarkText = text;
    });
  }

  Future<void> _preparePdf() async {
    // 🔒 [المرحلة 1 - بند 2] فحص أمني جديد قبل فتح أي PDF. لو فشل، شاشة الحظر
    // بتظهر وبتقفل الشاشة دي (راجع _onSecurityBlockChanged).
    if (!await SecurityMonitor.instance.guard('open_pdf')) return;
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null; // lets "Retry" re-enter this method from the error page
      _loadingMessage = "جار تهيئة الحماية...";
    });

    try {
      // آخر صفحة محفوظة لهذا الملف (تفشل بأمان إلى الصفحة 1).
      try {
        _resumePage = await _store.loadLastPage();
      } catch (_) {
        _resumePage = 1;
      }
      _lastSavedPage = _resumePage;
      _trackLastPage = false;

      setState(() {
        _loadingMessage = "جار التحميل المباشر...";
      });

      // Fail fast, with OUR error page, when the device has no network at all.
      // Without this the request would first sit through the App Check token
      // retries in ApiClient's interceptor (up to ~10 s) before failing.
      if (!await _hasNetworkConnection()) {
        final failure = PdfLoadFailure.noInternet();
        _recordPdfFailure(
          const SocketException('No network connectivity (pre-flight check)'),
          StackTrace.current,
          failure,
        );
        if (mounted) {
          setState(() {
            _error = failure;
            _loading = false;
          });
        }
        return;
      }

      // ── Online: download into memory through the PINNED Dio client ──────
      // ApiClient.instance trusts only the pinned roots, and its interceptor
      // adds x-app-secret, the App Check token, the JWT and x-device-id, so no
      // header is built here any more. Nothing is written to disk: the bytes
      // go to PDFium through an in-memory read callback (see build()).
      _pdfDownloadCancel?.cancel('superseded by a new attempt');
      final cancelToken = _pdfDownloadCancel = CancelToken();
      _lastProgressTick = -1;

      final Uint8List bytes = await OnlinePdfFetcher.fetch(
        dio: ApiClient.instance,
        url: '${ApiConstants.apiUrl}/secure/get-pdf',
        queryParameters: {'pdfId': widget.pdfId},
        cancelToken: cancelToken,
        onProgress: _onDownloadProgress,
      );

      if (mounted) {
        // ── Fix: force fresh PdfViewer to avoid first-open stuck loading ──
        // Create the controller INSIDE setState so it is never attached to
        // any widget until this exact rebuild — preventing a stale-controller
        // race on the first open after app launch.
        setState(() {
          _onlineBytes = bytes;
          _pdfController = PdfViewerController();
          _viewerKey = UniqueKey();
          _loading = false;
        });
      }
    } catch (e, stack) {
      // The user left mid-download: the cancel (or the transport error it
      // provokes) is expected, not a failure worth showing or reporting.
      if (!mounted) return;

      final failure = PdfLoadFailure.from(e, isOffline: false);
      _recordPdfFailure(e, stack, failure);
      setState(() {
        _error = failure; // sanitised text; the raw exception went to Crashlytics
        _loading = false;
      });
    }
  }

  /// Download progress -> loading message. setState runs once per percent (or
  /// per 0.5 MB when the server sent no length), not once per network chunk.
  void _onDownloadProgress(int received, int? total) {
    if (!mounted || !_loading) return;

    final int tick;
    final String message;
    if (total != null && total > 0) {
      tick = math.min(100, received * 100 ~/ total);
      message = "جار تجهيز الملف... $tick%";
    } else {
      tick = received ~/ (512 * 1024);
      message =
          "جار تجهيز الملف... ${(received / (1024 * 1024)).toStringAsFixed(1)} MB";
    }
    if (tick == _lastProgressTick) return;
    _lastProgressTick = tick;
    setState(() => _loadingMessage = message);
  }

  /// PDFium read callback for the in-memory online document (counterpart of
  /// [_customRead], which serves the encrypted offline file). Returns the
  /// number of bytes copied into [buffer]; 0 signals "nothing to read".
  Future<int> _readOnlineBytes(Uint8List buffer, int position, int size) async {
    try {
      if (_sessionToken == null) throw Exception("Unauthorized access context");
      final bytes = _onlineBytes;
      if (bytes == null) throw Exception("Document not loaded");

      if (position < 0 || position >= bytes.length) return 0;
      final int end = math.min(position + size, bytes.length);
      final int count = end - position;
      buffer.setRange(0, count, bytes, position);
      return count;
    } catch (e) {
      debugPrint("Online Read Error: $e");
      return 0;
    }
  }

  /// Best-effort connectivity check via connectivity_plus. Fails OPEN: if the
  /// check itself errors or times out we assume the network is fine and let
  /// the real request decide, rather than blocking on an unreliable signal.
  /// (Same approach as native_video_player_screen.dart.)
  Future<bool> _hasNetworkConnection() async {
    try {
      final results = await Connectivity()
          .checkConnectivity()
          .timeout(const Duration(seconds: 3));
      return results.isNotEmpty && !results.contains(ConnectivityResult.none);
    } catch (_) {
      return true;
    }
  }

  /// Sends a load failure to Crashlytics as a NON-fatal error, tagged so it can
  /// be filtered (pdf_id / pdf_mode / pdf_failure_kind). The raw exception is
  /// reported as-is for debugging; only the on-screen text is sanitised.
  /// Never throws: reporting must not break the error page.
  void _recordPdfFailure(
      Object error, StackTrace? stackTrace, PdfLoadFailure failure) {
    try {
      final crashlytics = CrashReporter.instance;
      unawaited(crashlytics.setCustomKey('pdf_id', widget.pdfId));
      unawaited(
          crashlytics.setCustomKey('pdf_mode', 'online'));
      unawaited(crashlytics.setCustomKey('pdf_failure_kind', failure.kind.name));
      unawaited(crashlytics.recordError(
        error,
        stackTrace,
        reason: 'PDF viewer load failed (${failure.kind.name})',
        fatal: false,
      ));
    } catch (e) {
      debugPrint('Crashlytics report failed: $e');
    }
  }

  /// Replaces pdfrx's built-in error banner (which prints the exception text,
  /// including the request URL, plus a full stack trace). Called by pdfrx from
  /// build(), so reporting is de-duplicated by exception identity.
  Widget _viewerErrorBannerBuilder(
    BuildContext context,
    Object error,
    StackTrace? stackTrace,
    PdfDocumentRef documentRef,
  ) {
    final failure = PdfLoadFailure.from(error, isOffline: false);
    if (!identical(_lastReportedViewerError, error)) {
      _lastReportedViewerError = error;
      _recordPdfFailure(error, stackTrace, failure);
    }
    return _buildErrorContent(failure);
  }

  /// "Retry" on the error page: runs the whole preparation again (re-checks
  /// for a local download, connectivity and App Check, then builds a fresh
  /// viewer with a new key so pdfrx performs a brand-new load).
  Future<void> _retry() async {
    if (!mounted) return;
    _lastReportedViewerError = null;
    await _preparePdf();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return _buildLoadingView();
    if (_error != null) return _buildErrorView();
    // _pdfController is guaranteed non-null here: _preparePdf() always
    // assigns it before setting _loading = false.
    final controller = _pdfController!;

    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: AppColors.backgroundPrimary,
      endDrawer: _buildPageDrawer(),
      appBar: _buildAppBar(),
      body: Stack(
        children: [
          PdfViewer.custom(
            key: _viewerKey,
            fileSize: _onlineBytes!.length,
            read: _readOnlineBytes,
            // An identifier, never a URL or a path: this name can end
            // up in logs. Unique per PDF; the document is released when
            // the viewer goes away, so retries never reuse a stale one.
            sourceName: 'online-pdf:${widget.pdfId}',
            controller: controller,
            params: _buildPdfParams(),
          ),
          _buildWatermark(),
        ],
      ),
    );
  }

  // --- Widgets أساسية (محافظة على شكل التطبيق الأصلي) ---

  Widget _buildLoadingView() {
    return Scaffold(
      backgroundColor: AppColors.backgroundPrimary,
      body: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            CircularProgressIndicator(color: AppColors.accentYellow),
            const SizedBox(height: 20),
            Text(_loadingMessage,
                style: TextStyle(
                    color: AppColors.accentYellow,
                    fontWeight: FontWeight.bold)),
          ],
        ),
      ),
    );
  }

  /// Full-screen error (failure detected BEFORE the viewer was built, e.g. no
  /// network). Failures that happen inside the viewer use the same content via
  /// [_viewerErrorBannerBuilder], so both look identical.
  Widget _buildErrorView() {
    return Scaffold(
      backgroundColor: AppColors.backgroundPrimary,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        leading: BackButton(color: AppColors.accentYellow),
      ),
      body: _buildErrorContent(_error!),
    );
  }

  /// The error page body: icon, a short user-safe message and a Retry button.
  /// Shows nothing from the underlying exception (no URL, host, path or stack).
  Widget _buildErrorContent(PdfLoadFailure failure) {
    // Exhaustive: adding a new PdfLoadFailureKind without choosing an icon here
    // becomes a compile error instead of a silent gap.
    final IconData icon = switch (failure.kind) {
      PdfLoadFailureKind.noInternet ||
      PdfLoadFailureKind.timeout =>
        LucideIcons.wifiOff,
      PdfLoadFailureKind.notFound ||
      PdfLoadFailureKind.corrupted ||
      PdfLoadFailureKind.tooLarge =>
        LucideIcons.fileX,
      PdfLoadFailureKind.insecureConnection ||
      PdfLoadFailureKind.unauthorized ||
      PdfLoadFailureKind.server ||
      PdfLoadFailureKind.unknown =>
        LucideIcons.alertCircle,
    };

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 72,
              height: 72,
              decoration: BoxDecoration(
                color: AppColors.error.withOpacity(0.12),
                shape: BoxShape.circle,
              ),
              child: Icon(icon, size: 34, color: AppColors.error),
            ),
            const SizedBox(height: 20),
            Text(
              failure.message,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: AppColors.textPrimary,
                fontSize: 15,
                height: 1.6,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 24),
            ElevatedButton.icon(
              onPressed: _retry,
              icon: const Icon(LucideIcons.refreshCw, size: 18),
              label: const Text('إعادة المحاولة'),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.accentYellow,
                foregroundColor: AppColors.backgroundPrimary,
                padding:
                    const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  PreferredSizeWidget _buildAppBar() {
    return AppBar(
      title: Row(
        children: [
          Expanded(
              child: Text(widget.title,
                  style: TextStyle(fontSize: 14, color: AppColors.textPrimary),
                  overflow: TextOverflow.ellipsis)),
        ],
      ),
      backgroundColor: AppColors.backgroundSecondary,
      leading: BackButton(
          color: AppColors.accentYellow,
          onPressed: () async {
            await _flushLastPage();
            if (context.mounted) Navigator.pop(context);
          }),
      actions: [
        IconButton(
          tooltip: 'تصغير',
          icon: Icon(LucideIcons.zoomOut, color: AppColors.accentYellow),
          onPressed: () => _zoomBy(1 / _zoomStep),
        ),
        IconButton(
          tooltip: 'تكبير',
          icon: Icon(LucideIcons.zoomIn, color: AppColors.accentYellow),
          onPressed: () => _zoomBy(_zoomStep),
        ),
        IconButton(
          icon: Icon(LucideIcons.list, color: AppColors.accentYellow),
          onPressed: () => _scaffoldKey.currentState?.openEndDrawer(),
        ),
      ],
    );
  }

  // ───────────────────────── التكبير / التصغير ─────────────────────────

  /// معامل الضرب لكل ضغطة على زر التكبير/التصغير.
  static const double _zoomStep = 1.25;

  /// يكبّر/يصغّر حول مركز الشاشة، مع الالتزام بحدّي minScale/maxScale الخاصين
  /// بالملف (انظر pdf_zoom_policy.dart).
  void _zoomBy(double factor) {
    final c = _pdfController;
    if (c == null || !c.isReady) return;
    try {
      final target =
          math.min(math.max(c.currentZoom * factor, c.minScale), c.maxScale);
      c.setZoom(c.centerPosition, target,
              duration: const Duration(milliseconds: 150))
          .ignore();
    } catch (_) {
      // العارض لم يكتمل تخطيطه بعد.
    }
  }

  /// 💧 العلامة المائية للـ PDF — الودجت المشتركة، وتتحكم فيها إعدادات المدرس
  /// (تفعيل، المحتوى، التخطيط، العدد، الحجم، الشفافية، الزاوية). الافتراضي هو
  /// الشكل القديم: نصّان بزاوية -0.5 راديان، حجم 16، شفافية 0.22.
  Widget _buildWatermark() {
    if (_watermarkText.isEmpty) return const SizedBox.shrink();
    return PdfWatermarkOverlay(config: _wm.pdf, text: _watermarkText);
  }

  Widget _buildPageDrawer() {
    return Drawer(
      backgroundColor: AppColors.backgroundSecondary,
      width: 250,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 40, 16, 16),
            child: Text("فهرس الصفحات",
                style: TextStyle(
                    color: AppColors.accentYellow,
                    fontWeight: FontWeight.bold,
                    fontSize: 16)),
          ),
          const Divider(color: Colors.white10),
          Expanded(
            child: _totalPages == 0
                ? Center(
                    child: CircularProgressIndicator(
                        color: AppColors.accentYellow))
                : ListView.builder(
                    itemCount: _totalPages,
                    itemBuilder: (context, index) {
                      final pageNum = index + 1;
                      final isCurrent = _pdfController?.pageNumber == pageNum;
                      return ListTile(
                        title: Text("صفحة $pageNum",
                            style: TextStyle(
                                color: isCurrent
                                    ? AppColors.accentYellow
                                    : AppColors.textPrimary,
                                fontWeight: isCurrent
                                    ? FontWeight.bold
                                    : FontWeight.normal)),
                        leading: Icon(LucideIcons.fileText,
                            color: isCurrent
                                ? AppColors.accentYellow
                                : AppColors.textSecondary,
                            size: 18),
                        onTap: () {
                          _pdfController?.goToPage(pageNumber: pageNum);
                          Navigator.pop(context);
                        },
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  // --- إعداد عارض PDF ---

  PdfViewerParams _buildPdfParams() {
    return PdfViewerParams(
      backgroundColor: AppColors.backgroundPrimary,
      // Replace pdfrx's native error page (raw exception + URL + stack trace)
      // with ours. A tear-off, not an inline closure: instance-method tear-offs
      // are equal across rebuilds, so PdfViewerParams stays == between frames.
      errorBannerBuilder: _viewerErrorBannerBuilder,
      // افتح على آخر صفحة كان عندها الطالب (ضمن حدود عدد صفحات الملف).
      calculateInitialPageNumber: (document, controller) {
        final total = document.pages.length;
        if (total <= 0) return null;
        return _resumePage.clamp(1, total);
      },
      onViewerReady: (document, controller) {
        // من الآن فصاعداً أي تغيّر للصفحة هو من المستخدم فعلاً فنحفظه.
        _trackLastPage = true;
      },
      layoutPages: PdfLayoutEngine.layout,
      pageAnchor: PdfLayoutEngine.anchorStart,
      pageAnchorEnd: PdfLayoutEngine.anchorEnd,
      scrollHorizontallyByMouseWheel:
          PdfLayoutEngine.scrollHorizontallyByMouseWheel,
      scrollPhysics: PdfLayoutEngine.scrollPhysics,
      // ── Fix (الزوم يُقصّ غصباً إلى وضع ثابت في ملفات دون غيرها): كان
      // minScale = 0.25 مطلقاً، وفي الملفات ذات الصفحات الكبيرة بالنقاط يكون
      // عرض الصفحة < 0.25 فيقصّ العارض الزوم إلى 0.25 بعد أي pinch. الآن الحدّ
      // الأدنى نسبي لزوم الفتح (عرض الصفحة) لكل ملف، مع بقاء التصغير أكثر من
      // عرض الصفحة ممكناً. maxScale/minScale تُضبط داخل المزوّد (لا يجوز الجمع
      // بينها وبين sizeDelegateProvider). التفاصيل في pdf_zoom_policy.dart.
      sizeDelegateProvider: const RelativeMinScaleSizeDelegateProvider(
        maxScale: 8.0,
        minScaleFactor: 0.35,
      ),
      // تحديد/نسخ النص معطّل دائماً (قارئ للقراءة فقط).
      textSelectionParams: PdfTextSelectionParams(enabled: false),
      loadingBannerBuilder: (context, bytesDownloaded, totalBytes) {
        return Center(
          child: Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
                color: Colors.black54, borderRadius: BorderRadius.circular(12)),
            child: CircularProgressIndicator(color: AppColors.accentYellow),
          ),
        );
      },
      onDocumentChanged: (document) {
        if (mounted) setState(() => _totalPages = document?.pages.length ?? 0);
      },
      onPageChanged: (pageNumber) {
        if (pageNumber != null) {
          _activePage = pageNumber;
          if (_trackLastPage) _scheduleLastPageSave();
        }
      },
    );
  }
}
