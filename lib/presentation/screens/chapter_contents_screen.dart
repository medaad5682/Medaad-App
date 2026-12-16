import 'package:flutter/material.dart';
import 'package:dio/dio.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../../core/services/crash_reporter.dart'; // 🪟 بديل Crashlytics
import '../../core/utils/windows_texts.dart';

import '../../core/constants/app_colors.dart';
import '../../core/services/app_state.dart';
import '../../core/services/storage_service.dart';
import '../../core/services/api_client.dart';
import '../../core/services/watermark_repository.dart'; // 💧 كاش إعدادات العلامة المائية (للأوفلاين)
import '../../data/models/watermark_config.dart';
import 'video_player_screen.dart';
import 'pdf_viewer_screen.dart';
import '../../core/constants/api_constants.dart';
import '../../data/models/player_settings_model.dart';
import '../../l10n/generated/app_localizations.dart';
import 'package:Medaad/presentation/widgets/directional_icon.dart';
import 'package:Medaad/presentation/widgets/marquee_text.dart';

class ChapterContentsScreen extends StatefulWidget {
  final Map<String, dynamic> chapter;
  final String courseTitle;
  final String subjectTitle;
  final String subjectId;
  final Map<String, dynamic>? playerSettings;

  /// 💧 إعدادات العلامة المائية من آخر جلب لمحتوى المادة (تمرّرها شاشة المادة).
  final WatermarkConfig? watermark;

  const ChapterContentsScreen({
    super.key,
    required this.chapter,
    required this.courseTitle,
    required this.subjectTitle,
    required this.subjectId,
    this.playerSettings,
    this.watermark,
  });

  @override
  State<ChapterContentsScreen> createState() => _ChapterContentsScreenState();
}

class _ChapterContentsScreenState extends State<ChapterContentsScreen> {
  String activeTab = 'videos';
  final String _baseUrl = ApiConstants.baseUrl;
  late Map<String, dynamic> _currentChapter;
  // 💧 آخر إعداد علامة مائية وصل (يتحدّث مع كل جلب لمحتوى المادة)
  WatermarkConfig? _watermark;
  bool _isLoading = false;
  @override
  void initState() {
    super.initState();
    _currentChapter = widget.chapter;
    _watermark = widget.watermark;
  }

  // showLoader=false (السحب للتحديث): لا نستبدل القائمة بدائرة تحميل لأن RefreshIndicator
  // يعرض مؤشره الخاص. لو فشل التحديث تبقى البيانات الحالية معروضة كما هي.
  Future<void> _refreshChapterData({bool showLoader = true}) async {
    if (showLoader) setState(() => _isLoading = true);
    try {
      final res = await ApiClient.instance.get(
        '$_baseUrl/api/windows/secure/get-subject-content',
        queryParameters: {'subjectId': widget.subjectId},
      );

      if (mounted && res.statusCode == 200) {
        final chapters = res.data['chapters'] as List;
        final updatedChapter = chapters.firstWhere(
          (c) => c['id'].toString() == _currentChapter['id'].toString(),
          orElse: () => _currentChapter,
        );

        // 💧 آخر جلب ناجح ⇒ يستبدل الكاش المحلي (يعتمد عليه التشغيل الأوفلاين)
        final freshWatermark = await WatermarkRepository.instance
            .ingest(widget.subjectId, res.data['watermark']);
        if (!mounted) return;

        setState(() {
          _currentChapter = Map<String, dynamic>.from(updatedChapter);
          if (freshWatermark != null) _watermark = freshWatermark;
        });
      }
    } catch (e) {
      CrashReporter.instance
          .recordError(e, StackTrace.current, reason: 'Refresh Chapter Failed');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  // 🔄 السحب للتحديث: يعيد جلب محتوى المادة بصمت ويحدّث بيانات هذا الفصل فقط.
  Future<void> _onPullToRefresh() => _refreshChapterData(showLoader: false);

  // ---------------------------------------------------------------------------
  // 🟢 دوال مساعدة لفك الإعدادات وتطبيق الشروط (Players & Downloads)
  // ---------------------------------------------------------------------------

  // ===========================================================================
  // 1. منطق المشاهدة (Watch Logic) واختيار المشغل
  // ===========================================================================

  void _showPlayerSelectionDialog(Map<String, dynamic> video) {
    final bool hasYoutubeId = video['hasId'] == true || 
        (video['youtube_video_id'] != null && video['youtube_video_id'].toString().isNotEmpty);
    
    final settings = PlayerSettings.fromJson(widget.playerSettings);
    final players = settings.getSortedEnabledPlayers(hasYoutubeId);

    showModalBottomSheet(
      context: context,
      backgroundColor: AppColors.backgroundSecondary,
      // ✅ isScrollControlled: true يتيح للـ bottom sheet أن يشغل حتى 80%
      // من الشاشة بدلاً من النصف الافتراضي، مما يمنع الـ overflow عند 3+ مشغلات.
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) {
        return Container(
          // ✅ تحديد ارتفاع أقصى لمنع تجاوز حدود الشاشة
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.80,
          ),
          padding: EdgeInsets.only(
            left: 24,
            right: 24,
            top: 24,
            // ✅ padding إضافي أسفل الـ sheet لتجنب تداخل لوحة المفاتيح
            bottom: MediaQuery.of(context).viewInsets.bottom + 24,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                AppLocalizations.of(context)!.selectPlayerTitle,
                style: TextStyle(
                  color: AppColors.textPrimary,
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 1.0,
                ),
              ),
              const SizedBox(height: 24),
              if (players.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(16.0),
                  child: Text(AppLocalizations.of(context)!.noActivePlayersAvailable, style: const TextStyle(color: Colors.white54)),
                )
              else
                // ✅ Flexible + SingleChildScrollView: يمنع الـ overflow ويتيح
                // التمرير عند وجود أكثر من 3 مشغلات في القائمة.
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: players.map((player) {
                        IconData icon = LucideIcons.playCircle;
                        if (player.engine == PlayerEngine.explodeDirect) icon = LucideIcons.rocket;
                        if (player.engine == PlayerEngine.bunnyHls) icon = LucideIcons.server;
                        if (player.engine == PlayerEngine.bunnyNative) icon = LucideIcons.shieldCheck;
                        if (player.engine == PlayerEngine.youtube) icon = LucideIcons.playSquare;

                        return Padding(
                          padding: const EdgeInsets.only(bottom: 16.0),
                          child: _buildOptionTile(
                            icon: icon,
                            title: player.name,
                            subtitle: player.description,
                            onTap: () {
                              Navigator.pop(context);
                              if (player.engine == PlayerEngine.youtube) {
                                // 🪟 مشغل YouTube (WebView) غير متاح على Windows
                                _showErrorSnackBar(
                                    WindowsTexts.youtubeUnavailable(this.context));
                              } else if (player.engine ==
                                  PlayerEngine.explodeDirect) {
                                _fetchAndPlayWithExplode(video);
                              } else {
                                // bunny_hls / bunny_native: نفس نقطة get-video-id،
                                // ويُعرضان عبر media_kit (VideoPlayerScreen).
                                _fetchAndPlayVideo(video,
                                    engine: PlayerEngine.bunnyHls);
                              }
                            },
                          ),
                        );
                      }).toList(),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _fetchAndPlayVideo(Map<String, dynamic> video, {required String engine}) async {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => Center(child: CircularProgressIndicator(color: AppColors.accentYellow)),
    );

    try {
      final res = await ApiClient.instance.get(
        '$_baseUrl/api/windows/secure/get-video-id',
        queryParameters: {'lessonId': video['id'].toString()},
        options: Options(
          receiveTimeout: const Duration(minutes: 3),
          sendTimeout: const Duration(minutes: 3),
        ),
      );

      if (mounted) Navigator.pop(context);

      if (res.statusCode == 200) {
        final data = res.data;
        final String videoTitle = data['db_video_title'] ?? video['title'];

{
          // engine == bunny_hls أو bunny_native: نفس بيانات الجودات القادمة
          // من get-video-id، الفرق فقط في شاشة العرض المستخدَمة.
          Map<String, String> qualities = {};
          if (data['availableQualities'] != null) {
            for (var q in data['availableQualities']) {
              if (q['url'] != null) {
                qualities["${q['quality']}p"] = q['url'];
              }
            }
          }
          if (qualities.isEmpty && data['url'] != null) {
            qualities["Auto"] = data['url'];
          }

          if (qualities.isNotEmpty) {
{
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => VideoPlayerScreen(
                    streams: qualities,
                    title: videoTitle,
                    lessonId: video['id'].toString(),
                    watermark: _watermark,
                    subjectId: widget.subjectId,
                  ),
                ),
              );
            }
          } else {
            CrashReporter.instance.log("No streamable URLs found for lesson: ${video['id']}");
            _showErrorSnackBar("No playable stream found.");
          }
        }
      } else {
        _showErrorSnackBar(res.data['message'] ?? "Access Denied");
      }
    } catch (e, stack) {
      if (mounted) Navigator.pop(context);
      CrashReporter.instance.recordError(e, stack, reason: 'Play Video Exception');
      _showErrorSnackBar(_describeAccessError(e,
          fallback: "Connection Error: Please check internet"));
    }
  }

  Future<void> _fetchAndPlayWithExplode(Map<String, dynamic> video) async {
    CrashReporter.instance.log("🚀 Starting Direct Play (Explode) for: ${video['title']}");
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => Center(child: CircularProgressIndicator(color: AppColors.accentYellow)),
    );

    try {
      final res = await ApiClient.instance.get(
        '$_baseUrl/api/windows/secure/get-stream-proxy',
        queryParameters: {'lessonId': video['id'].toString()},
        options: Options(
          receiveTimeout: const Duration(minutes: 3),
          sendTimeout: const Duration(minutes: 3),
        ),
      );

      if (mounted) Navigator.pop(context);

      if (res.statusCode == 200) {
        final data = res.data;
        final String videoTitle = data['db_video_title'] ?? video['title'];
        final List<dynamic> rawQualities = data['availableQualities'] ?? [];

        if (rawQualities.isNotEmpty) {
          Map<String, String> processedQualities = {};

          String? bestAudioUrl;
          try {
            final audioObj = rawQualities.firstWhere(
                (q) => q['type'] == 'audio_only',
                orElse: () => null);
            bestAudioUrl = audioObj?['url'];
          } catch (_) {}

          for (var item in rawQualities) {
            String url = item['url'];
            String qualityKey = "${item['quality']}p";
            String type = item['type'];

            if (type == 'audio_only') continue;

            if (type == 'video_only' && bestAudioUrl != null) {
              processedQualities[qualityKey] = "$url|$bestAudioUrl";
            } else {
              processedQualities[qualityKey] = url;
            }
          }

          if (processedQualities.isNotEmpty) {
            CrashReporter.instance.log("✅ Streams processed. Launching player.");
            Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => VideoPlayerScreen(
                  streams: processedQualities,
                  title: videoTitle,
                  // ✅ [RESUME] لحفظ/استعادة موضع المشاهدة فقط (بدون lessonId
                  // عشان ما نفعّلش جلب روابط Bunny عند إعادة المحاولة).
                  progressLessonId: video['id'].toString(),
                  watermark: _watermark,
                  subjectId: widget.subjectId,
                ),
              ),
            );
          } else {
            CrashReporter.instance.log("⚠️ No valid video qualities processed.");
            _showErrorSnackBar("No playable streams found.");
          }
        } else {
          _showErrorSnackBar("Video streams unavailable.");
        }
      } else {
        CrashReporter.instance.log("❌ Server Error: ${res.statusCode}");
        _showErrorSnackBar("Server Error: ${res.statusCode}");
      }
    } catch (e, stack) {
      if (mounted) Navigator.pop(context);
      CrashReporter.instance.recordError(e, stack, reason: "Direct Stream Error");
      _showErrorSnackBar(
          _describeAccessError(e, fallback: "Connection Error or Timeout."));
    }
  }

  // ===========================================================================
  // UI Building Methods
  // ===========================================================================

  @override
  Widget build(BuildContext context) {
    final videos = (_currentChapter['videos'] as List? ?? []).cast<Map<String, dynamic>>();
    final pdfs = (_currentChapter['pdfs'] as List? ?? []).cast<Map<String, dynamic>>();

    return WillPopScope(
      onWillPop: () async {
        Navigator.pop(context, _currentChapter);
        return false;
      },
      child: Scaffold(
        backgroundColor: AppColors.backgroundPrimary,
        body: SafeArea(
          child: Column(
            children: [
              // Header
              Container(
                color: AppColors.backgroundPrimary.withOpacity(0.95),
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(24.0),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Expanded(
                            child: Row(
                              children: [
                                GestureDetector(
                                  onTap: () {
                                    Navigator.pop(context, _currentChapter);
                                  },
                                  child: Container(
                                    padding: const EdgeInsets.all(12),
                                    decoration: BoxDecoration(
                                      color: AppColors.backgroundSecondary,
                                      borderRadius: BorderRadius.circular(16),
                                      border: Border.all(
                                          color: AppColors.textSecondary
                                              .withOpacity(0.1)),
                                      boxShadow: const [
                                        BoxShadow(
                                            color: Colors.black12,
                                            blurRadius: 4)
                                      ],
                                    ),
                                    child: DirectionalFlip(child: Icon(LucideIcons.arrowLeft,
                                        color: AppColors.accentYellow,
                                        size: 20)),
                                  ),
                                ),
                                const SizedBox(width: 16),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      MarqueeText(
                                        _currentChapter['title']
                                            .toString()
                                            .toUpperCase(),
                                        style: TextStyle(
                                          fontSize: 18,
                                          fontWeight: FontWeight.bold,
                                          color: AppColors.textPrimary,
                                          letterSpacing: -0.5,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        "${widget.courseTitle} > ${widget.subjectTitle}",
                                        style: TextStyle(
                                          fontSize: 9,
                                          fontWeight: FontWeight.bold,
                                          color: AppColors.accentYellow
                                              .withOpacity(0.8),
                                          letterSpacing: 1.0,
                                        ),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),


                        ],
                      ),
                    ),

                    // Tabs
                    Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 24.0, vertical: 8.0),
                      child: Container(
                        padding: const EdgeInsets.all(4),
                        decoration: BoxDecoration(
                          color: AppColors.backgroundSecondary,
                          borderRadius: BorderRadius.circular(50),
                          border: Border.all(
                              color: AppColors.textSecondary.withOpacity(0.1)),
                        ),
                        child: Row(
                          children: [
                            _buildTab(AppLocalizations.of(context)!.videosTabLabel, 'videos'),
                            _buildTab(AppLocalizations.of(context)!.pdfsTabLabel, 'pdfs'),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              // Content List
              Expanded(
                child: _isLoading
                    ? Center(
                        child: CircularProgressIndicator(
                            color: AppColors.accentYellow))
                    : RefreshIndicator(
                        color: AppColors.accentYellow,
                        backgroundColor: AppColors.backgroundSecondary,
                        onRefresh: _onPullToRefresh,
                        child: activeTab == 'videos'
                            ? _buildVideosList(videos)
                            : _buildPdfsList(pdfs),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTab(String title, String key) {
    final isActive = activeTab == key;
    return Expanded(
      child: GestureDetector(
        onTap: () => setState(() => activeTab = key),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            color: isActive ? AppColors.backgroundPrimary : Colors.transparent,
            borderRadius: BorderRadius.circular(50),
            boxShadow: isActive
                ? [const BoxShadow(color: Colors.black12, blurRadius: 4)]
                : [],
          ),
          child: Text(
            title.toUpperCase(),
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.bold,
              color:
                  isActive ? AppColors.accentYellow : AppColors.textSecondary,
              letterSpacing: 1.5,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildVideosList(List<Map<String, dynamic>> videos) {
    if (videos.isEmpty)
      return _buildEmptyState(LucideIcons.monitorPlay, AppLocalizations.of(context)!.noVideoLessonsMessage);

    return ListView.builder(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(24),
      itemCount: videos.length,
      itemBuilder: (context, index) {
        final video = videos[index];
        final String videoId = video['id'].toString();
        final String duration = video['duration']?.toString() ?? "--:--";
        return Container(
          margin: const EdgeInsets.only(bottom: 16),
          decoration: BoxDecoration(
            color: AppColors.backgroundSecondary,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: AppColors.textSecondary.withOpacity(0.1)),
            boxShadow: const [BoxShadow(color: Colors.black12, blurRadius: 8)],
          ),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: AppColors.backgroundPrimary,
                        borderRadius: BorderRadius.circular(12),
                        boxShadow: const [
                          BoxShadow(color: Colors.black26, blurRadius: 2)
                        ],
                      ),
                      child: Icon(LucideIcons.play,
                          color: AppColors.accentOrange, size: 18),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          MarqueeText(
                            video['title'].toString().toUpperCase(),
                            style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.bold,
                                color: AppColors.textPrimary),
                          ),
                          
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              Text(
                                AppLocalizations.of(context)!.videoLabel,
                                style: TextStyle(
                                    fontSize: 9,
                                    fontWeight: FontWeight.bold,
                                    color: AppColors.textSecondary.withOpacity(0.7)),
                              ),
                              if (duration != "--:--" && duration != "00:00" && duration.trim().isNotEmpty) ...[
                                Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 6.0),
                                  child: Icon(LucideIcons.clock, 
                                      size: 10, color: AppColors.textSecondary.withOpacity(0.5)),
                                ),
                                Text(
                                  duration,
                                  style: TextStyle(
                                      fontSize: 9,
                                      fontWeight: FontWeight.bold,
                                      color: AppColors.accentYellow.withOpacity(0.9)),
                                ),
                              ]
                            ],
                          ),

                          // ✅ حالة معالجة الفيديو على Bunny Stream — تظهر للمعلم فقط
                          // (تماماً كما تظهر في لوحة تحكم الويب: في انتظار المعالجة /
                          // قيد المعالجة / جاهز) — تُقرأ من حقل encoding_status


                        ],
                      ),
                    ),


                  ],
                ),
              ),
              Divider(
                  height: 1, color: AppColors.textSecondary.withOpacity(0.1)),
              Row(
                  children: [
                    Expanded(
                      child: _buildActionButton(
                        AppLocalizations.of(context)!.watchNowButton,
                        AppColors.accentYellow,
                        () => _showPlayerSelectionDialog(video),
                      ),
                    ),


                  ],
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildPdfsList(List<Map<String, dynamic>> pdfs) {
    if (pdfs.isEmpty)
      return _buildEmptyState(LucideIcons.fileText, AppLocalizations.of(context)!.noPdfFilesMessage);

    return ListView.builder(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(24),
      itemCount: pdfs.length,
      itemBuilder: (context, index) {
        final pdf = pdfs[index];
        final String pdfId = pdf['id'].toString();

        return Container(
          margin: const EdgeInsets.only(bottom: 16),
          decoration: BoxDecoration(
            color: AppColors.backgroundSecondary,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: AppColors.textSecondary.withOpacity(0.1)),
            boxShadow: const [BoxShadow(color: Colors.black12, blurRadius: 8)],
          ),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: AppColors.backgroundPrimary,
                        borderRadius: BorderRadius.circular(12),
                        boxShadow: const [
                          BoxShadow(color: Colors.black26, blurRadius: 2)
                        ],
                      ),
                      child: Icon(LucideIcons.fileText,
                          color: AppColors.accentYellow, size: 18),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          MarqueeText(
                            pdf['title'].toString().toUpperCase(),
                            style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.bold,
                                color: AppColors.textPrimary),
                          ),
                          const SizedBox(height: 4),
                          Text(AppLocalizations.of(context)!.studyMaterialLabel,
                              style: TextStyle(
                                  fontSize: 9,
                                  fontWeight: FontWeight.bold,
                                  color: AppColors.textSecondary
                                      .withOpacity(0.7))),
                        ],
                      ),
                    ),


                  ],
                ),
              ),
              Divider(
                  height: 1, color: AppColors.textSecondary.withOpacity(0.1)),
              Row(
                children: [
                  Expanded(
                    child: _buildActionButton(
                        AppLocalizations.of(context)!.openFileButton, AppColors.accentYellow, () {
                      Navigator.push(
                          context,
                          MaterialPageRoute(
                              builder: (_) => PdfViewerScreen(
                                  pdfId: pdfId,
                                  title: pdf['title'],
                                  watermark: _watermark,
                                  subjectId: widget.subjectId)));
                    }),
                  ),


                ],
              ),
            ],
          ),
        );
      },
    );
  }

  // --- Widgets مساعدة ---

  Widget _buildOptionTile(
      {required IconData icon,
      required String title,
      required String subtitle,
      required VoidCallback onTap}) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AppColors.backgroundPrimary,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppColors.textSecondary.withOpacity(0.1)),
        ),
        child: Row(
          children: [
            Icon(icon, color: AppColors.accentYellow, size: 32),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: TextStyle(
                          color: AppColors.textPrimary,
                          fontSize: 14,
                          fontWeight: FontWeight.bold)),
                  const SizedBox(height: 4),
                  Text(subtitle,
                      style: TextStyle(
                          color: AppColors.textSecondary.withOpacity(0.5),
                          fontSize: 10)),
                ],
              ),
            ),
            DirectionalFlip(child: Icon(LucideIcons.chevronRight,
                color: AppColors.textSecondary.withOpacity(0.6), size: 18)),
          ],
        ),
      ),
    );
  }

  Widget _buildActionButton(String label, Color color, VoidCallback onTap) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Container(
          height: 48,
          alignment: Alignment.center,
          child: Text(label.toUpperCase(),
              style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 1.5,
                  color: color)),
        ),
      ),
    );
  }

  Widget _buildStatusButton(String label, Color color, IconData icon) {
    return Container(
      height: 48,
      alignment: Alignment.center,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 6),
          Text(label,
              style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 1.5,
                  color: color)),
        ],
      ),
    );
  }

  Widget _buildEmptyState(IconData icon, String message) {
    // 🔄 قابلة للسحب للتحديث حتى لو القائمة فاضية (RefreshIndicator يحتاج عنصراً قابلاً للتمرير)
    return LayoutBuilder(builder: (context, constraints) {
      final double minHeight =
          constraints.hasBoundedHeight ? constraints.maxHeight : 0;
      return SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: minHeight),
          child: Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon,
                    size: 48,
                    color: AppColors.textSecondary.withOpacity(0.3)),
                const SizedBox(height: 16),
                Text(message.toUpperCase(),
                    style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 2.0,
                        color: AppColors.textSecondary.withOpacity(0.5))),
              ],
            ),
          ),
        ),
      );
    });
  }

  void _showErrorSnackBar(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message), backgroundColor: AppColors.error));
  }

  // ⏳ [Feature B] يميّز رسالة خطأ حقيقية قادمة من السيرفر (403 "Access
  // Denied"، بما فيها حالة انتهاء صلاحية الاشتراك إن أرفقها السيرفر عبر حقل
  // `reason`) عن خطأ اتصال فعلي (لا يوجد رد من السيرفر أصلاً). قبل هذا
  // التعديل كان أي 403 (لأن Dio يرمي استثناءً لكل رد غير 2xx) يظهر للطالب
  // كـ"خطأ اتصال" مضلّل رغم أن السيرفر رد فعلياً برفض واضح.
  String _describeAccessError(dynamic e, {required String fallback}) {
    if (e is DioException && e.response != null) {
      final data = e.response!.data;
      String? reason;
      String? serverMessage;
      if (data is Map) {
        reason = data['reason']?.toString();
        serverMessage = (data['message'] ?? data['error'])?.toString();
      }

      if (reason == 'expired') {
        return AppState.isArabic
            ? 'انتهت صلاحية اشتراكك في هذا المحتوى، جدد اشتراكك للمتابعة'
            : 'Your access to this content has expired. Please renew your subscription.';
      }

      if (e.response!.statusCode == 403) {
        return serverMessage ??
            (AppState.isArabic
                ? 'لا تملك صلاحية الوصول لهذا المحتوى'
                : 'Access Denied');
      }

      if (serverMessage != null) return serverMessage;
    }
    // لا يوجد رد من السيرفر إطلاقاً -> هذا فعلاً خطأ اتصال/انترنت.
    return fallback;
  }
}
