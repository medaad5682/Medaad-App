import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../../data/models/watermark_config.dart';
import 'app_state.dart';
import 'storage_service.dart';

/// 💧 مسؤول عن إعدادات العلامة المائية: الكاش المحلي + اختيار الإعداد المناسب.
///
/// القاعدة (حسب المطلوب): التشغيل الأوفلاين يتبع **آخر إعداد وصل** من
/// `get-subject-content` للمادة نفسها.
///   - [ingest] تُستدعى بعد كل جلب ناجح لمحتوى المادة وتستبدل الكاش.
///   - رد بدون `watermark` (سيرفر قديم) أو فشل الشبكة ⇒ لا نمس آخر نسخة محفوظة.
///   - القراءة بالترتيب: الإعداد الممرّر من الشاشة ← كاش المادة ← الافتراضي.
///   - للمحتوى المحمّل: نجيب subjectId من عنصر downloads_box ثم كاش المادة.
class WatermarkRepository {
  WatermarkRepository._();
  static final WatermarkRepository instance = WatermarkRepository._();

  static const String _boxName = 'settings_box';
  static const String _prefix = 'wm_cfg_';

  // نسخة في الذاكرة لتفادي قراءة Hive في كل مرة
  final Map<String, WatermarkConfig> _memory = {};
  final Map<String, String> _lastWritten = {};

  /// يمسح نسخة الذاكرة فقط (الكاش المحفوظ في Hive يبقى) — يحاكي إعادة تشغيل
  /// التطبيق في الاختبارات، ويصلح للاستدعاء عند تسجيل الخروج.
  void resetMemoryCache() {
    _memory.clear();
    _lastWritten.clear();
  }

  String? _key(dynamic subjectId) {
    final s = subjectId?.toString().trim();
    if (s == null || s.isEmpty || s == 'null') return null;
    return '$_prefix$s';
  }

  /// يحفظ آخر إعداد وصل من السيرفر للمادة [subjectId] ويرجعه كـ [WatermarkConfig].
  /// يرجع null (بدون أي كتابة) لو الرد لا يحتوي على إعداد صالح.
  Future<WatermarkConfig?> ingest(dynamic subjectId, dynamic watermarkJson) async {
    final key = _key(subjectId);
    if (key == null || watermarkJson is! Map) return null;

    final cfg = WatermarkConfig.fromJson(watermarkJson);
    _memory[key] = cfg;

    try {
      final encoded = jsonEncode(cfg.toJson());
      if (_lastWritten[key] == encoded) return cfg; // لا تغيير ⇒ لا كتابة
      final box = await StorageService.openBox(_boxName);
      await box.put(key, encoded);
      _lastWritten[key] = encoded;
    } catch (e) {
      debugPrint('⚠️ WatermarkRepository.ingest failed to persist: $e');
    }
    return cfg;
  }

  /// آخر إعداد محفوظ للمادة (ذاكرة ثم Hive) أو null.
  Future<WatermarkConfig?> cached(dynamic subjectId) async {
    final key = _key(subjectId);
    if (key == null) return null;
    final mem = _memory[key];
    if (mem != null) return mem;

    try {
      final box = await StorageService.openBox(_boxName);
      final raw = box.get(key);
      if (raw is String && raw.isNotEmpty) {
        final cfg = WatermarkConfig.fromJson(jsonDecode(raw));
        _memory[key] = cfg;
        _lastWritten[key] = raw;
        return cfg;
      }
    } catch (e) {
      debugPrint('⚠️ WatermarkRepository.cached failed: $e');
    }
    return null;
  }

  /// يحدد الإعداد لتشغيل عنصر (فيديو أو PDF):
  ///   1) [passed] الممرّر من الشاشة (أونلاين — من آخر جلب)
  ///   2) كاش [subjectId] الممرّر
  ///   3) subjectId المخزّن مع عنصر التحميل (downloads_box) ثم كاشه
  ///   4) الافتراضي (السلوك القديم)
  Future<WatermarkConfig> resolve({
    WatermarkConfig? passed,
    dynamic subjectId,
    String? downloadedItemId,
    bool isPdf = false,
  }) async {
    if (passed != null) return passed;

    var sid = subjectId;
    if ((sid == null || sid.toString().isEmpty) &&
        downloadedItemId != null &&
        downloadedItemId.isNotEmpty) {
      sid = await _subjectIdOfDownload(downloadedItemId, isPdf);
    }

    final fromCache = await cached(sid);
    return fromCache ?? WatermarkConfig.defaults;
  }

  Future<String?> _subjectIdOfDownload(String itemId, bool isPdf) async {
    try {
      final box = await StorageService.openBox('downloads_box');
      final item = box.get(isPdf ? 'pdf_$itemId' : 'vid_$itemId');
      if (item is Map) {
        final sid = item['subjectId']?.toString();
        if (sid != null && sid.isNotEmpty) return sid;
      }
    } catch (e) {
      debugPrint('⚠️ WatermarkRepository download lookup failed: $e');
    }
    return null;
  }

  /// نص العلامة للمستخدم الحالي حسب [content] (phone / username / both).
  /// يقرأ من AppState ثم من auth_box (للأوفلاين) مع سلسلة fallback القديمة.
  Future<String> resolveText(String content) async {
    String phone = '', username = '', name = '', email = '';

    String read(Map? m, List<String> keys) {
      if (m == null) return '';
      for (final k in keys) {
        final v = m[k];
        if (v != null && v.toString().trim().isNotEmpty) return v.toString().trim();
      }
      return '';
    }

    final data = AppState().userData;
    phone = read(data, ['phone']);
    username = read(data, ['username']);
    name = read(data, ['name', 'first_name']);
    email = read(data, ['email']);

    if (phone.isEmpty || username.isEmpty || (name.isEmpty && email.isEmpty)) {
      try {
        final Box box = Hive.isBoxOpen('auth_box')
            ? Hive.box('auth_box')
            : await StorageService.openBox('auth_box');
        if (phone.isEmpty) phone = (box.get('phone') ?? '').toString().trim();
        if (username.isEmpty) username = (box.get('username') ?? '').toString().trim();
        if (name.isEmpty) {
          name = (box.get('name') ?? box.get('first_name') ?? '').toString().trim();
        }
        if (email.isEmpty) email = (box.get('email') ?? '').toString().trim();
      } catch (_) {}
    }

    return buildWatermarkText(
      content: content,
      phone: phone,
      username: username,
      name: name,
      email: email,
    );
  }
}
