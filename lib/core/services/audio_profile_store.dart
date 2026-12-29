import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// 🔊 ذاكرة دائمة لبروفايل الصوت الحصري الناجح لكل جهاز صوت.
///
/// المفتاح = اسم جهاز الصوت + صيغته الافتراضية في ويندوز (بنضمّ الصيغة عشان
/// لو الطالب غيّرها من إعدادات الصوت الاختيار القديم يتلغي تلقائيًا).
/// القيمة = بصمة البروفايل `channels|format|samplerate`.
///
/// بنحفظ بروفايل بس بعد ما يثبت (بدون under-runs) فترة كافية، وبنمسحه فورًا
/// لو رجع يقطّع — راجع `_onUnderrunStorm` في video_player_screen.dart.
/// أي فشل في القراءة/الكتابة بيتبلع: الذاكرة تحسين مش شرط للتشغيل.
class AudioProfileStore {
  AudioProfileStore._();

  static const String _prefKey = 'exclusive_audio_profiles_v1';
  static const int _maxEntries = 20;

  static Future<Map<String, String>> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefKey);
      if (raw == null || raw.isEmpty) return <String, String>{};
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return <String, String>{};
      return decoded.map<String, String>(
          (k, v) => MapEntry(k.toString(), v.toString()));
    } catch (_) {
      return <String, String>{};
    }
  }

  static Future<void> _store(Map<String, String> map) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefKey, jsonEncode(map));
    } catch (_) {}
  }

  /// البصمة المحفوظة لهذا الجهاز/الصيغة، أو null.
  static Future<String?> get(String key) async {
    if (key.isEmpty) return null;
    return (await _load())[key];
  }

  /// احفظ [sig] كبروفايل ثابت لـ [key] (الأحدث في آخر الترتيب).
  static Future<void> save(String key, String sig) async {
    if (key.isEmpty) return;
    final map = await _load();
    if (map[key] == sig) return;
    map.remove(key);
    map[key] = sig;
    while (map.length > _maxEntries) {
      map.remove(map.keys.first);
    }
    await _store(map);
  }

  /// امسح الاختيار المحفوظ لـ [key] لو هو نفس [sig] (يعني اللي فشل).
  static Future<void> forget(String key, String sig) async {
    if (key.isEmpty) return;
    final map = await _load();
    if (map[key] != sig) return;
    map.remove(key);
    await _store(map);
  }
}
