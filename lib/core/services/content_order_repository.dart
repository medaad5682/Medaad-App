import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'app_state.dart';
import 'storage_service.dart';

/// 🔢 ترتيب المحتوى كما هو في الكورس (مصدر الحقيقة: ترتيب السيرفر).
///
/// المشكلة التي يحلها: شاشات التنزيلات كانت تعرض الملفات بترتيب مفاتيح
/// downloads_box، وهو ترتيب **اكتمال التنزيل** وليس ترتيب الكورس. هذا الكلاس
/// يحفظ لكل مادة "لقطة" بترتيب الفصول والدروس (نفس نمط WatermarkRepository)
/// فتستطيع شاشات التنزيلات الترتيب بها حتى بدون إنترنت.
///
///   - [ingest] تُستدعى بعد كل جلب ناجح لمحتوى المادة وتستبدل اللقطة القديمة
///     (فيتبع الترتيب أي تعديل لاحق من المدرّس، وتنطبق على التنزيلات القديمة
///     أيضاً لأن المطابقة بمعرّف الدرس واسم الفصل وليست مخزّنة داخل سجل التنزيل).
///   - ترتيب الكورسات والمواد يُقرأ من AppState().myLibrary (محفوظة أوفلاين،
///     وهي نفس الترتيب الذي تعرضه شاشة المكتبة وشاشة مواد الكورس).
///   - أي عنصر غير معروف الترتيب يُوضع بعد المعروف وبترتيب اكتمال التنزيل
///     (السلوك القديم) كحل احتياطي.
class ContentOrderRepository {
  ContentOrderRepository._();
  static final ContentOrderRepository instance = ContentOrderRepository._();

  // نفس الصندوق الذي يستخدمه WatermarkRepository (مفتوح عند بدء التطبيق).
  static const String _boxName = 'settings_box';
  static const String _prefix = 'content_order_';

  /// قيمة كبيرة لعنصر غير معروف الترتيب كي يذهب لآخر القائمة.
  static const int unknown = 1 << 30;

  final Map<String, _SubjectOrder> _memory = {};
  final Map<String, String> _lastWritten = {};

  void resetMemoryCache() {
    _memory.clear();
    _lastWritten.clear();
  }

  String? _key(dynamic subjectId) {
    final s = subjectId?.toString().trim();
    if (s == null || s.isEmpty || s == 'null') return null;
    return '$_prefix$s';
  }

  // ---------------------------------------------------------------------------
  // الكتابة: لقطة ترتيب مادة واحدة من رد get-subject-content
  // ---------------------------------------------------------------------------

  Future<void> ingest(dynamic subjectId, dynamic content) async {
    final key = _key(subjectId);
    if (key == null || content is! Map) return;
    final chapters = content['chapters'];
    if (chapters is! List) return;

    final Map<String, int> chapterOrder = {};
    final Map<String, int> lessonOrder = {};
    int counter = 0; // عدّاد متصاعد عبر كل الفصول ⇒ قابل للمقارنة عالمياً

    void walk(dynamic list, String prefix) {
      if (list is! List) return;
      for (final lesson in list) {
        if (lesson is! Map || lesson['id'] == null) continue;
        lessonOrder.putIfAbsent('$prefix${lesson['id']}', () => counter++);
      }
    }

    for (int ci = 0; ci < chapters.length; ci++) {
      final ch = chapters[ci];
      if (ch is! Map) continue;
      final title = ch['title']?.toString();
      if (title != null) chapterOrder.putIfAbsent(title, () => ci);
      walk(ch['videos'], 'vid_');
      walk(ch['pdfs'], 'pdf_');
    }

    final snapshot = _SubjectOrder(chapterOrder, lessonOrder);
    _memory[key] = snapshot;

    try {
      final encoded = jsonEncode(snapshot.toJson());
      if (_lastWritten[key] == encoded) return; // لا تغيير ⇒ لا كتابة
      final box = await StorageService.openBox(_boxName);
      await box.put(key, encoded);
      _lastWritten[key] = encoded;
    } catch (e) {
      debugPrint('⚠️ ContentOrderRepository.ingest failed to persist: $e');
    }
  }

  // ---------------------------------------------------------------------------
  // القراءة (متزامنة — تُستدعى من build)
  // ---------------------------------------------------------------------------

  _SubjectOrder? _snapshot(dynamic subjectId) {
    final key = _key(subjectId);
    if (key == null) return null;
    final mem = _memory[key];
    if (mem != null) return mem;

    try {
      if (!Hive.isBoxOpen(_boxName)) return null;
      final raw = Hive.box(_boxName).get(key);
      if (raw is String && raw.isNotEmpty) {
        final snap = _SubjectOrder.fromJson(jsonDecode(raw));
        _memory[key] = snap;
        _lastWritten[key] = raw;
        return snap;
      }
    } catch (e) {
      debugPrint('⚠️ ContentOrderRepository snapshot read failed: $e');
    }
    return null;
  }

  /// ترتيب الفصل [chapterTitle] داخل المادة [subjectId] (أو [unknown]).
  int chapterIndex(dynamic subjectId, String chapterTitle) {
    return _snapshot(subjectId)?.chapters[chapterTitle] ?? unknown;
  }

  /// ترتيب الدرس بمفتاح التنزيل ('vid_<id>' أو 'pdf_<id>') داخل المادة.
  int lessonIndex(dynamic subjectId, String storageKey) {
    return _snapshot(subjectId)?.lessons[storageKey] ?? unknown;
  }

  // ---------------------------------------------------------------------------
  // ترتيب الكورسات والمواد من المكتبة المحفوظة
  // ---------------------------------------------------------------------------

  /// موضع كل كورس مستقل (غير تابع لباقة) في المكتبة: العنوان ← الفهرس.
  Map<String, int> standaloneCourseIndexes() {
    final Map<String, int> result = {};
    final library = AppState().myLibrary;
    for (int i = 0; i < library.length; i++) {
      final item = library[i];
      if (item['type'] == 'package') continue;
      final title = item['title']?.toString();
      if (title != null) result.putIfAbsent(title, () => i);
    }
    return result;
  }

  /// موضع كل باقة في المكتبة: id الباقة ← الفهرس.
  Map<String, int> packageIndexes() {
    final Map<String, int> result = {};
    final library = AppState().myLibrary;
    for (int i = 0; i < library.length; i++) {
      final item = library[i];
      if (item['type'] != 'package' || item['id'] == null) continue;
      result.putIfAbsent(item['id'].toString(), () => i);
    }
    return result;
  }

  /// معرّفات مواد الكورس [courseTitle] بنفس ترتيب ظهورها في الكورس، أو null
  /// لو الكورس غير موجود في المكتبة المحفوظة.
  List<String>? subjectIdsOfCourse(String courseTitle) {
    List<String>? fromItem(dynamic item) {
      if (item is! Map || item['title']?.toString() != courseTitle) return null;
      final owned = item['owned_subjects'];
      if (owned is! List || owned.isEmpty) return null;
      return [
        for (final s in owned)
          if (s is Map && s['id'] != null) s['id'].toString()
      ];
    }

    for (final item in AppState().myLibrary) {
      if (item['type'] == 'package' && item['courses'] is List) {
        for (final course in item['courses']) {
          final ids = fromItem(course);
          if (ids != null) return ids;
        }
      } else {
        final ids = fromItem(item);
        if (ids != null) return ids;
      }
    }
    return null;
  }
}

class _SubjectOrder {
  final Map<String, int> chapters;
  final Map<String, int> lessons;

  _SubjectOrder(this.chapters, this.lessons);

  Map<String, dynamic> toJson() => {'c': chapters, 'l': lessons};

  factory _SubjectOrder.fromJson(dynamic json) {
    Map<String, int> read(dynamic m) {
      if (m is! Map) return {};
      final out = <String, int>{};
      m.forEach((k, v) {
        if (v is num) out[k.toString()] = v.toInt();
      });
      return out;
    }

    final map = json is Map ? json : const {};
    return _SubjectOrder(read(map['c']), read(map['l']));
  }
}
