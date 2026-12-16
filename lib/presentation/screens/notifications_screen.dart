import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:intl/intl.dart';
import '../../core/constants/app_colors.dart';
import '../../core/constants/api_constants.dart';
import '../../core/services/api_client.dart';
// ✅ [FIX] كانت هذه الشاشة تفتح auth_box عبر Hive.openBox() مباشرة —
// بلا مفتاح تشفير (HiveAesCipher) وبلا المرور بقفل التزامن
// (_openInFlight) أو بوابة الجاهزية (_AppReadyGate) الموجودين في
// StorageService. auth_box دائماً صندوق مُشفَّر (راجع
// StorageService._openBoxInternal) — فتحه هنا بدون الـ cipher كان إما
// يفشل بفك التشفير إن لم يكن مفتوحاً بعد من مكان آخر، أو (لو كان مفتوحاً
// بالفعل بمثيله المشفَّر الصحيح) يعمل بالصدفة فقط لأن Hive.openBox()
// يُرجع نفس المثيل المفتوح مسبقاً متجاهلاً أي معامل تشفير جديد. الآن
// نستخدم StorageService.openBox() كبقية التطبيق: نفس المفتاح، نفس
// القفل، ونفس نتيجة الفتح المُتقاسَمة مع splash_screen.dart إن كانت قد
// فتحته بالفعل.
import '../../core/services/storage_service.dart';
import 'package:dio/dio.dart';
import '../../l10n/generated/app_localizations.dart';
import 'package:Medaad/presentation/widgets/directional_icon.dart';

class NotificationsScreen extends StatefulWidget {
  const NotificationsScreen({super.key});

  @override
  State<NotificationsScreen> createState() => _NotificationsScreenState();
}

class _NotificationsScreenState extends State<NotificationsScreen> {
  bool _isLoading = true;
  List<dynamic> _notifications = [];
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _fetchNotifications();
  }

  Future<void> _fetchNotifications() async {
    try {
      var box = await StorageService.openBox('auth_box');
      String? token = box.get('jwt_token');

      // ✅ التحقق من تسجيل الدخول (وجود التوكن يكفي للتحقق)
      if (token == null) {
        if (mounted) {
          setState(() {
            _errorMessage = AppLocalizations.of(context)!.pleaseLoginToViewNotifications;
            _isLoading = false;
          });
        }
        return;
      }

      // ✅ الاعتماد على ApiClient دون الحاجة لحقن الهيدرز يدوياً
      final response = await ApiClient.instance.get(
        '${ApiConstants.baseUrl}/api/windows/student/get-notifications',
        options: Options(headers: {
    'x-user-id': box.get('user_id'), // ✅ إضافة المعرف هنا
  }),
      );

      if (response.statusCode == 200 && response.data['success'] == true) {
        if (mounted) {
          setState(() {
            _notifications = response.data['notifications'] ?? [];
            _isLoading = false;
            _errorMessage = null;
          });
        }
      } else {
        if (mounted) {
          setState(() {
            _errorMessage = AppLocalizations.of(context)!.failedToLoadNotifications;
            _isLoading = false;
          });
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _errorMessage = AppLocalizations.of(context)!.connectionErrorTryAgainLater;
          _isLoading = false;
        });
      }
    }
  }

  String _formatDate(String isoDate) {
    try {
      final date = DateTime.parse(isoDate).toLocal();
      final now = DateTime.now();
      final difference = now.difference(date);

      if (difference.inDays == 0 && now.day == date.day) {
        return AppLocalizations.of(context)!.todayAtLabel(DateFormat.jm().format(date));
      } else if (difference.inDays == 1 || (difference.inDays == 0 && now.day != date.day)) {
        return AppLocalizations.of(context)!.yesterdayAtLabel(DateFormat.jm().format(date));
      } else {
        return DateFormat('yyyy/MM/dd - h:mm a').format(date);
      }
    } catch (e) {
      return isoDate;
    }
  }

  @override
  Widget build(BuildContext context) {
    // استكشاف وضع الثيم الحالي (مظلم أم مضيء) لضبط الألوان تلقائياً
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    
    // الألوان المتكيفة
    final Color bgColor = isDark ? AppColors.backgroundPrimary : const Color(0xFFF8F9FA);
    final Color appBarColor = isDark ? AppColors.backgroundSecondary : Colors.white;
    final Color cardColor = isDark ? AppColors.backgroundSecondary : Colors.white;
    final Color textColor = isDark ? Colors.white : const Color(0xFF212529);
    final Color subTextColor = isDark ? Colors.white70 : const Color(0xFF6C757D);
    final Color borderColor = isDark ? Colors.white.withOpacity(0.05) : Colors.black.withOpacity(0.05);

    return Scaffold(
      backgroundColor: bgColor,
      appBar: AppBar(
        backgroundColor: appBarColor,
        elevation: isDark ? 0 : 1,
        shadowColor: Colors.black.withOpacity(0.1),
        centerTitle: true,
        title: Text(
          AppLocalizations.of(context)!.notificationsTitle,
          style: TextStyle(
            color: textColor,
            fontWeight: FontWeight.bold,
            fontSize: 18,
          ),
        ),
        leading: IconButton(
          icon: DirectionalFlip(child: Icon(LucideIcons.arrowLeft, color: textColor)),
          onPressed: () => Navigator.pop(context),
        ),
      ),
      body: _isLoading
          ? Center(child: CircularProgressIndicator(color: AppColors.accentYellow))
          : _errorMessage != null
              ? Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(LucideIcons.wifiOff, size: 64, color: AppColors.error.withOpacity(0.7)),
                      const SizedBox(height: 16),
                      Text(_errorMessage!, style: TextStyle(color: AppColors.error, fontSize: 16)),
                      const SizedBox(height: 16),
                      ElevatedButton(
                        onPressed: () {
                          setState(() => _isLoading = true);
                          _fetchNotifications();
                        },
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.accentYellow,
                          foregroundColor: Colors.black,
                        ),
                        child: Text(AppLocalizations.of(context)!.retry, style: TextStyle(fontWeight: FontWeight.bold)),
                      )
                    ],
                  ),
                )
              : _notifications.isEmpty
                  ? Center(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(LucideIcons.bellOff, size: 80, color: subTextColor.withOpacity(0.3)),
                          const SizedBox(height: 16),
                          Text(AppLocalizations.of(context)!.noNotificationsYet, 
                            style: TextStyle(color: subTextColor, fontSize: 16, fontWeight: FontWeight.w500)),
                        ],
                      ),
                    )
                  : RefreshIndicator(
                      color: AppColors.accentYellow,
                      backgroundColor: cardColor,
                      onRefresh: _fetchNotifications, // تحديث القائمة عند السحب للأسفل
                      child: ListView.builder(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
                        itemCount: _notifications.length,
                        physics: const AlwaysScrollableScrollPhysics(),
                        itemBuilder: (context, index) {
                          final notif = _notifications[index];
                          return Container(
                            margin: const EdgeInsets.only(bottom: 12),
                            padding: const EdgeInsets.all(16),
                            decoration: BoxDecoration(
                              color: cardColor,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(color: borderColor),
                              boxShadow: isDark ? [] : [
                                BoxShadow(
                                  color: Colors.black.withOpacity(0.03),
                                  blurRadius: 10,
                                  offset: const Offset(0, 4),
                                )
                              ],
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Container(
                                  padding: const EdgeInsets.all(12),
                                  decoration: BoxDecoration(
                                    color: AppColors.accentYellow.withOpacity(0.15),
                                    shape: BoxShape.circle,
                                  ),
                                  child: Icon(LucideIcons.bellRing, color: AppColors.accentYellow, size: 22),
                                ),
                                const SizedBox(width: 16),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        notif['title'] ?? AppLocalizations.of(context)!.newNotificationFallback,
                                        style: TextStyle(
                                          color: textColor, 
                                          fontWeight: FontWeight.bold, 
                                          fontSize: 15,
                                        ),
                                      ),
                                      const SizedBox(height: 6),
                                      Text(
                                        notif['body'] ?? '',
                                        style: TextStyle(
                                          color: subTextColor, 
                                          fontSize: 13, 
                                          height: 1.5,
                                        ),
                                      ),
                                      const SizedBox(height: 12),
                                      Row(
                                        children: [
                                          Icon(LucideIcons.clock, size: 12, color: subTextColor.withOpacity(0.7)),
                                          const SizedBox(width: 4),
                                          Text(
                                            _formatDate(notif['created_at']),
                                            style: TextStyle(
                                              color: subTextColor.withOpacity(0.8), 
                                              fontSize: 11,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
    );
  }
}
