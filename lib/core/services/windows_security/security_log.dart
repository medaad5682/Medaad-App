// 🔒 لوج أمان تشخيصي (مؤقت) — بيكتب في نفس ملف startup.log اللي بيكتب فيه الـ
// runner (C++) و main.dart، فتشوف كل حاجة في مكان واحد بالترتيب الزمني.
// بيشتغل بس لو SecurityPolicy.verboseLog = true. أي فشل في الكتابة بيتجاهل.
// لما الملف يعدّي 2MB بيتنقل لـ startup.log.old (نسخة واحدة قديمة بس).
//
// ⚡ الكتابة مُجمَّعة: السطور بتتراكم في buffer وبتتكتب دفعة واحدة كل ~300ms
// (أو فورًا لو الـ buffer كبر). قبل كده كل سطر كان بيعمل existsSync +
// lengthSync + كتابة متزامنة بـ flush على الـ UI isolate — ومع رسائل mpv
// المتكررة (مئات الـ under-runs) ده كان بيزوّد الحِمل على المشغّل نفسه.
library;

import 'dart:async';
import 'dart:io';

import 'security_policy.dart';

class SecurityLog {
  SecurityLog._();

  static const int _maxBytes = 2 * 1024 * 1024;
  static const int _flushEveryBytes = 64 * 1024;
  static const Duration _flushDelay = Duration(milliseconds: 300);

  static final StringBuffer _buf = StringBuffer();
  static Timer? _timer;
  static String? _path;
  static bool _pathFailed = false;

  /// [tag] تصنيف قصير (scan / block / guard / report / proxy / integrity ...).
  static void write(String tag, String message) {
    if (!SecurityPolicy.verboseLog) return;
    try {
      _buf.write(
          '${DateTime.now().toIso8601String()}  [sec:$tag] $message\n');
      if (_buf.length >= _flushEveryBytes) {
        _timer?.cancel();
        _flush();
      } else {
        _timer ??= Timer(_flushDelay, _flush);
      }
    } catch (_) {}
  }

  /// اكتب أي سطور متراكمة فورًا (مفيد قبل إقفال التطبيق).
  static void flushNow() {
    _timer?.cancel();
    _flush();
  }

  static String? _resolvePath() {
    if (_pathFailed) return null;
    final cached = _path;
    if (cached != null) return cached;
    try {
      final base = Platform.environment['LOCALAPPDATA'];
      if (base == null || base.isEmpty) {
        _pathFailed = true;
        return null;
      }
      final sep = Platform.pathSeparator;
      final dir = Directory('$base${sep}Medaad');
      if (!dir.existsSync()) dir.createSync(recursive: true);
      return _path = '${dir.path}${sep}startup.log';
    } catch (_) {
      _pathFailed = true;
      return null;
    }
  }

  static void _flush() {
    _timer = null;
    if (_buf.isEmpty) return;
    final text = _buf.toString();
    _buf.clear();
    try {
      final path = _resolvePath();
      if (path == null) return;
      final file = File(path);
      if (file.existsSync() && file.lengthSync() > _maxBytes) {
        final old = File('$path.old');
        if (old.existsSync()) old.deleteSync();
        file.renameSync(old.path);
      }
      file.writeAsStringSync(text, mode: FileMode.append);
    } catch (_) {}
  }
}
