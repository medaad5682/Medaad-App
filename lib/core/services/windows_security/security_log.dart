// 🔒 لوج أمان تشخيصي (مؤقت) — بيكتب في نفس ملف startup.log اللي بيكتب فيه الـ
// runner (C++) و main.dart، فتشوف كل حاجة في مكان واحد بالترتيب الزمني.
// بيشتغل بس لو SecurityPolicy.verboseLog = true. أي فشل في الكتابة بيتجاهل.
// لما الملف يعدّي 2MB بيتنقل لـ startup.log.old (نسخة واحدة قديمة بس).
library;

import 'dart:io';

import 'security_policy.dart';

class SecurityLog {
  SecurityLog._();

  static const int _maxBytes = 2 * 1024 * 1024;

  /// [tag] تصنيف قصير (scan / block / guard / report / proxy / integrity ...).
  static void write(String tag, String message) {
    if (!SecurityPolicy.verboseLog) return;
    try {
      final base = Platform.environment['LOCALAPPDATA'];
      if (base == null || base.isEmpty) return;
      final sep = Platform.pathSeparator;
      final dir = Directory('$base${sep}Medaad');
      if (!dir.existsSync()) dir.createSync(recursive: true);
      final path = '${dir.path}${sep}startup.log';
      final file = File(path);
      if (file.existsSync() && file.lengthSync() > _maxBytes) {
        final old = File('$path.old');
        if (old.existsSync()) old.deleteSync();
        file.renameSync(old.path);
      }
      file.writeAsStringSync(
        '${DateTime.now().toIso8601String()}  [sec:$tag] $message\n',
        mode: FileMode.append,
        flush: true,
      );
    } catch (_) {}
  }
}
