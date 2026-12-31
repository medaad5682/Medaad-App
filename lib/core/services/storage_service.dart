import 'dart:convert';
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'crash_reporter.dart'; // 🪟 بديل Crashlytics (يرسل للسيرفر)
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// ✅ [FIX] يُرمى عندما نعلم أن مفتاح التشفير تم إنشاؤه مسبقاً على هذا
/// الجهاز، لكن لا يمكن قراءته حالياً من Keychain/Keystore (خطأ عابر في
/// قناة الاتصال الأصلية، وليس عدم وجود المفتاح فعلياً). هذا الاستثناء
/// مميّز عمداً حتى لا تتعامل openBox() مع هذه الحالة كتلف بيانات وتحذف
/// الصندوق — فالبيانات سليمة، المفتاح فقط غير قابل للقراءة مؤقتاً.
class StorageKeyUnavailableException implements Exception {
  final String message;
  StorageKeyUnavailableException(this.message);
  @override
  String toString() => 'StorageKeyUnavailableException: $message';
}

class StorageService {
  // مخزن المفاتيح الآمن (على Windows: Credential Locker / DPAPI).
  static const _secureStorage = FlutterSecureStorage();

  static List<int>? _encryptionKey;

  // ✅ [FIX] يمنع تعدد التنفيذ المتزامن لـ _getKey(). بعد جعل initTheme()،
  // initLocale()، و _initStorageAfterAppReady() تعمل جميعاً بالتوازي فور
  // runApp() (بدل التتابع كما كانت)، أصبح من الممكن أن تستدعي أكثر من
  // شاشة/دالة _getKey() في نفس اللحظة تقريباً. في أول تشغيل فعلي للتطبيق
  // (لا يوجد مفتاح بعد)، كان هذا يعني احتمال أن يولّد أكثر من استدعاء
  // متزامن مفتاحاً عشوائياً مختلفاً، فتُشفَّر بعض الصناديق بمفتاح وبعضها
  // الآخر بمفتاح مختلف ضمن نفس الجلسة — يظهر لاحقاً كفشل فك تشفير
  // "تلف بيانات" رغم أن كل شيء كان سليماً وقت الكتابة. هذا القفل يضمن أن
  // كل الاستدعاءات المتزامنة تنتظر نتيجة نفس عملية التوليد/الكتابة الوحيدة
  // بدل تكرارها.
  static Future<List<int>>? _keyResolutionInFlight;

  static Future<List<int>> _getKey() {
    if (_encryptionKey != null) return Future.value(_encryptionKey!);
    return _keyResolutionInFlight ??= _resolveKey().whenComplete(() {
      _keyResolutionInFlight = null;
    });
  }

  // ✅ [FIX] علم دائم (يبقى عبر تحديثات التطبيق، ويُمسح فقط عند إلغاء
  // التثبيت) يسجّل أننا سبق ونجحنا في توفير hive_key على هذا الجهاز.
  // هذا هو الفيصل الوحيد الموثوق لمعرفة: هل هذا أول تشغيل فعلاً (لا يوجد
  // مفتاح بعد)، أم أن المفتاح موجود لكن قراءته فشلت مؤقتاً؟
  static const String _kKeyProvisionedFlag = 'storage_service_key_provisioned_v1';

  // ✅ [FIX] عداد دائم (عبر عمليات إقلاع التطبيق، وليس ضمن نفس الجلسة) لعدد
  // المرات المتتالية التي فشلت فيها قراءة hive_key رغم أنه كان مزوّداً من
  // قبل. الغرض: تمييز "خلل عابر يزول خلال ثوانٍ/عمليات إعادة تشغيل قليلة"
  // عن "المفتاح فُقد فعلياً وبشكل دائم من Keychain/Keystore" (حالة نادرة
  // جداً لكن ممكنة). طالما العداد دون الحد، لا نلمس أي بيانات مطلقاً.
  static const String _kUnavailableStreakKey = 'storage_service_key_unavailable_streak_v1';

  // بعد هذا العدد من عمليات إقلاع متتالية فشلت جميعها في قراءة مفتاح موجود
  // مسبقاً، نعتبره فُقد فعلياً بشكل دائم بدل الاستمرار في حجب المستخدم عن
  // التطبيق للأبد، ونلجأ لتوليد مفتاح جديد كحل أخير موثّق.
  static const int _kMaxUnavailableStreakBeforeReset = 3;

  // يمنع زيادة العداد أكثر من مرة واحدة لكل تشغيل فعلي للتطبيق، حتى لو
  // استُدعيت openBox() عدة مرات ضمن نفس الجلسة (auth_box, settings_box,
  // downloads_box...) قبل أن تُحسم النتيجة.
  static bool _hasRecordedUnavailabilityThisRun = false;

  /// ✅ [FIX] محاولة قراءة hive_key من Keychain/Keystore مع إعادة محاولة
  /// (retry with backoff) بدل الاستسلام من أول فشل. الفشل هنا قد يكون
  /// null عابر أو PlatformException عابر (شائع خصوصاً في اللحظات الأولى
  /// بعد تحديث App Store، أو قبل أول فتح قفل للجهاز بعد إعادة تشغيله).
  static Future<String?> _readKeyWithRetry() async {
    const attempts = 3;
    for (var i = 0; i < attempts; i++) {
      try {
        final value = await _secureStorage.read(key: 'hive_key');
        if (value != null) return value;
      } catch (_) {
        // نتجاهل ونعيد المحاولة أدناه؛ الفشل الأخير فقط هو ما سيُعتمد عليه
      }
      if (i < attempts - 1) {
        await Future.delayed(Duration(milliseconds: 300 * (i + 1)));
      }
    }
    return null;
  }

  /// ✅ [FIX] نفس فلسفة `_readKeyWithRetry` تماماً، لكن للكتابة. كتابة أول
  /// تشغيل وكتابة "الحل الأخير" كانتا بلا أي حماية محلية — لو رمت الكتابة
  /// نفسها `PlatformException(-25308)` بسبب نفس سباق "مفتوح الآن بالضبط"،
  /// كانت تفلت من هنا دون أي إعادة محاولة، معتمدة بالكامل على المستدعي
  /// البعيد (`_openBoxSafely` في main.dart) لمنع كراش قاتل — وقد يتسبب ذلك
  /// أيضاً في أن يتعامل openBox() مع الفشل كـ"تلف بيانات" ويحذف صندوقاً حديث
  /// الإنشاء بلا داعٍ. الآن: نعيد المحاولة محلياً أولاً بنفس نمط القراءة، ولا
  /// نرمي أبداً من هنا — نُرجع false عند فشل كل المحاولات فيقرر المستدعي كيف
  /// يتصرف (الاستمرار بمفتاح في الذاكرة فقط لهذه الجلسة، دون رمي استثناء).
  static Future<bool> _writeKeyWithRetry(List<int> key) async {
    const attempts = 3;
    for (var i = 0; i < attempts; i++) {
      try {
        await _secureStorage.write(key: 'hive_key', value: base64Url.encode(key));
        return true;
      } catch (_) {
        // نتجاهل ونعيد المحاولة أدناه؛ نعتمد على النتيجة النهائية فقط
      }
      if (i < attempts - 1) {
        await Future.delayed(Duration(milliseconds: 300 * (i + 1)));
      }
    }
    return false;
  }

  /// دالة داخلية: توليد أو استرجاع مفتاح التشفير من المنطقة الآمنة للهاتف
  ///
  /// ✅ [FIX - جذر مشكلة تسجيل الخروج التلقائي بعد التحديث / الكراش عند
  /// الإقلاع] كانت النسخة القديمة تعتبر أي قراءة فاشلة (null أو استثناء)
  /// دليلاً على "أول تشغيل" فتقوم بتوليد مفتاح جديد وتكتبه فوق المفتاح
  /// الحقيقي — فيصبح أي صندوق Hive مشفّر بالمفتاح القديم (بما فيه
  /// auth_box الذي يحوي jwt_token) غير قابل لفك التشفير أبداً بعدها.
  /// الآن: نميّز بوضوح بين "لا يوجد مفتاح بعد" و"يوجد مفتاح لكن يتعذر
  /// قراءته الآن" عبر علم دائم في shared_preferences، ولا نقوم أبداً
  /// بالكتابة فوق مفتاح موجود مسبقاً.
  static Future<List<int>> _resolveKey() async {
    final prefs = await SharedPreferences.getInstance();
    final bool keyProvisionedBefore = prefs.getBool(_kKeyProvisionedFlag) ?? false;

    // 2. محاولة قراءة المفتاح من التخزين الآمن (Keystore/Keychain) مع إعادة محاولة
    final String? keyString = await _readKeyWithRetry();

    if (keyString != null) {
      // 3. وُجد المفتاح: استخدمه، وتأكد من ضبط العلم إن لم يكن مضبوطاً
      if (!keyProvisionedBefore) {
        await prefs.setBool(_kKeyProvisionedFlag, true);
      }
      // ✅ [FIX] نجاح القراءة يعني أن المشكلة كانت عابرة فعلاً: نصفّر عداد
      // الفشل المتتالي عبر عمليات الإقلاع حتى لا يتراكم من مرات فشل قديمة.
      await prefs.setInt(_kUnavailableStreakKey, 0);
      _encryptionKey = base64Url.decode(keyString);
      return _encryptionKey!;
    }

    if (keyProvisionedBefore) {
      // 4. ⚠️ نعلم من قبل أن هناك مفتاحاً تم إنشاؤه على هذا الجهاز، لكن
      // تعذّرت قراءته الآن رغم إعادة المحاولة. هذا عادة خطأ عابر في
      // التخزين الآمن (وليس "أول تشغيل") — لذا لا نولّد مفتاحاً بديلاً
      // فوراً هنا لأن ذلك سيُتلف كل البيانات المشفّرة الموجودة فعلياً.
      //
      // لكن إن استمر هذا الفشل عبر عدة عمليات إقلاع متتالية للتطبيق (وليس
      // مجرد إعادة محاولات ضمن نفس الاستدعاء)، فهذا يعني على الأرجح أن
      // المفتاح فُقد فعلياً وبشكل دائم (مثال نادر: تغيّر إعدادات التوقيع
      // أفقد الوصول القديم لـ Keychain نهائياً) — وحينها الاستمرار في
      // حماية بيانات لم تعد قابلة للاسترجاع أصلاً يعني فقط حبس المستخدم
      // خارج التطبيق للأبد، وهو أسوأ من إعادة تسجيل دخول لمرة واحدة.
      int streak = prefs.getInt(_kUnavailableStreakKey) ?? 0;
      if (!_hasRecordedUnavailabilityThisRun) {
        streak += 1;
        await prefs.setInt(_kUnavailableStreakKey, streak);
        _hasRecordedUnavailabilityThisRun = true;
      }

      if (streak < _kMaxUnavailableStreakBeforeReset) {
        // ما زلنا ضمن نافذة "قد يكون عابراً" — لا نلمس أي بيانات، نرمي
        // استثناءً مميزاً ليتعامل معه المستدعي (openBox) دون حذف أي شيء.
        throw StorageKeyUnavailableException(
          'hive_key was provisioned previously but is unreadable right now '
          '(consecutive-launch failure streak: $streak/$_kMaxUnavailableStreakBeforeReset).',
        );
      }

      // ⚠️ آخر حل موثّق: تجاوزنا حد المحاولات عبر عمليات إقلاع منفصلة.
      // نعتبر المفتاح القديم مفقوداً فعلياً ونولّد مفتاحاً جديداً بدل حبس
      // المستخدم للأبد. صناديق Hive المشفّرة بالمفتاح القديم لن تُفتح بهذا
      // المفتاح الجديد — ستتعامل openBox() مع ذلك عبر مسارها المعتاد لتلف
      // البيانات (حذف الصندوق وإعادة إنشائه فارغاً) بدل تحطم التطبيق، وهذا
      // يعني عملياً تسجيل خروج المستخدم لمرة واحدة، وليس حبساً دائماً.
      CrashReporter.instance.recordError(
        StorageKeyUnavailableException(
          'Forcing new hive_key as last-resort recovery after $streak consecutive failed app launches.',
        ),
        StackTrace.current,
        reason: 'hive_key considered permanently lost after repeated launch failures — regenerating',
        fatal: false,
      );

      final key = Hive.generateSecureKey();
      final persisted = await _writeKeyWithRetry(key);
      if (persisted) {
        await prefs.setInt(_kUnavailableStreakKey, 0);
      } else {
        // ✅ [FIX] فشلت حتى كتابة المفتاح الجديد بعد إعادة المحاولة (نفس
        // السباق أصاب الكتابة أيضاً، حالة نادرة جداً). لا نرمي استثناءً هنا
        // — نكمل بمفتاح في الذاكرة فقط لهذه الجلسة (التطبيق يعمل بشكل طبيعي
        // الآن) بدل تحويل هذا لكراش أو حذف صندوق. نترك عداد streak كما هو
        // فيُعاد تقييم الوضع من جديد في التشغيل القادم.
        CrashReporter.instance.recordError(
          StorageKeyUnavailableException(
            'Failed to persist last-resort hive_key after retries — continuing with in-memory-only key for this session.',
          ),
          StackTrace.current,
          reason: 'last-resort hive_key write also failed after retries',
          fatal: false,
        );
      }
      _encryptionKey = key;
      return _encryptionKey!;
    }

    // 5. أول تشغيل فعلي فعلاً (لا يوجد سجل سابق لمفتاح على هذا الجهاز):
    // نولّد مفتاحاً عشوائياً جديداً ونحفظه، ونضبط العلم.
    final key = Hive.generateSecureKey();
    final persisted = await _writeKeyWithRetry(key);
    if (persisted) {
      await prefs.setBool(_kKeyProvisionedFlag, true);
    } else {
      // ✅ [FIX] لم نتمكن من حفظ مفتاح أول تشغيل بعد إعادة المحاولة. عمداً
      // لا نضبط _kKeyProvisionedFlag هنا: بما أنه لا توجد بيانات مشفّرة
      // بعد بهذا المفتاح (أول تشغيل فعلاً)، لا خطر من معاملة التشغيل
      // القادم كـ"أول تشغيل" من جديد حتى تنجح الكتابة فعلياً — بدل الدخول
      // في مسار "مفتاح مفقود"/streak دون داعٍ. نكمل هذه الجلسة بمفتاح في
      // الذاكرة فقط حتى لا ينهار التطبيق.
      CrashReporter.instance.recordError(
        StorageKeyUnavailableException(
          'Failed to persist first-run hive_key after retries — continuing with in-memory-only key for this session.',
        ),
        StackTrace.current,
        reason: 'first-run hive_key write failed after retries',
        fatal: false,
      );
    }
    _encryptionKey = key;
    return _encryptionKey!;
  }

  // ✅ [FIX] يمنع استدعاء Hive.initFlutter() أكثر من مرة بالتوازي عند
  // الإقلاع. كان main.dart (_initStorageAfterAppReady) وsplash_screen.dart
  // (_initializeApp) يستدعيانها كلاهما بشكل مستقل فور runApp() — بنفس نمط
  // التزامن الموثق أسفل هذا التعليق مباشرة لـ openBox(). Hive.initFlutter()
  // نفسها لا تُحدث ضرراً عند التكرار، لكن التكرار المتزامن يعني انتظار
  // عمليتي path_provider منفصلتين بلا أي فائدة. أي مستدعٍ الآن يمر عبر
  // ensureInitialized() بدل استدعاء Hive.initFlutter() مباشرة، فتُنفَّذ مرة
  // واحدة فقط ويتقاسم الجميع نفس الـ Future.
  static Future<void>? _initFuture;

  static Future<void> ensureInitialized() {
    return _initFuture ??= _initHive().catchError((Object e, StackTrace st) {
      // ✅ [FIX] لو التهيئة فشلت، منخزّنش الفشل للأبد: المحاولة الجاية تعيد.
      _initFuture = null;
      throw e;
    });
  }

  // 🗄️ [FIX - قفل settings_box.lock (errno 33)] صناديق Hive كانت بتتخزّن في
  // فولدر Documents بتاع المستخدم (Hive.initFlutter() الافتراضي). على أجهزة كتير
  // Documents متزامن مع OneDrive (Known Folder Move) أو بيتفحص لحظيًا من الـ
  // antivirus، وده بيمسك ملف الـ .lock ويطلّع ERROR_LOCK_VIOLATION وقت الإقلاع.
  // دلوقتي بنخزّن في %LOCALAPPDATA%\Medaad\hive (مش متزامن ومش مكان
  // للمستخدم)، ونرحّل الصناديق القديمة من Documents مرة واحدة.
  static const List<String> _knownBoxNames = <String>[
    'auth_box',
    'settings_box',
    'exams_history_box',
    'video_progress_box',
    'pdf_drawings_db',
    'flashcard_progress_box',
    'flashcard_cache_box',
  ];

  static Future<void> _initHive() async {
    try {
      final base = Platform.environment['LOCALAPPDATA'];
      if (base != null && base.isNotEmpty) {
        final sep = Platform.pathSeparator;
        final target = Directory('$base${sep}Medaad${sep}hive');
        await target.create(recursive: true);
        try {
          final docs = await getApplicationDocumentsDirectory();
          await _migrateLegacyBoxes(docs.path, target.path);
        } catch (e, st) {
          // فشل الترحيل مش قاتل: الصناديق اللي ما اتنقلتش بتتنشأ من جديد
          // (نفس سلوك "تلف بيانات")، والمفتاح في secure storage مش في الملفات.
          CrashReporter.instance.recordError(
            e,
            st,
            reason: 'Hive legacy box migration failed (continuing with new dir)',
            fatal: false,
          );
        }
        Hive.init(target.path);
        return;
      }
    } catch (e, st) {
      CrashReporter.instance.recordError(
        e,
        st,
        reason: 'Hive local-appdata init failed (falling back to Documents)',
        fatal: false,
      );
    }
    // احتياطي: السلوك القديم (Documents).
    await Hive.initFlutter();
  }

  /// بينسخ ملفات الصناديق المعروفة من Documents للمكان الجديد (لو مش موجودة
  /// هناك)، وبعد التأكد من تطابق الحجم بيحاول يمسح القديم (best-effort).
  static Future<void> _migrateLegacyBoxes(String oldDir, String newDir) async {
    final sep = Platform.pathSeparator;
    for (final name in _knownBoxNames) {
      final oldFile = File('$oldDir$sep$name.hive');
      final newFile = File('$newDir$sep$name.hive');
      if (!await oldFile.exists() || await newFile.exists()) continue;
      try {
        final tmp = File('$newDir$sep$name.hive.migrating');
        if (await tmp.exists()) await tmp.delete();
        await oldFile.copy(tmp.path);
        if (await tmp.length() != await oldFile.length()) {
          await tmp.delete();
          continue; // الأصل اتغيّر أثناء النسخ (نسخة تانية شغالة): نحاول بعدين
        }
        await tmp.rename(newFile.path);
      } catch (_) {
        continue; // الأصل يفضل زي ما هو ونحاول في التشغيل الجاي
      }
      // الأصل اتنسخ بنجاح: نشيل القديم والـ lock بتاعه (best-effort).
      for (final ext in const ['.hive', '.lock', '.hivec']) {
        try {
          final f = File('$oldDir$sep$name$ext');
          if (await f.exists()) await f.delete();
        } catch (_) {}
      }
    }
  }

  /// ERROR_SHARING_VIOLATION (32) / ERROR_LOCK_VIOLATION (33): عملية تانية
  /// (نسخة تانية من التطبيق، OneDrive، antivirus) ماسكة ملف الصندوق أو الـ .lock.
  static bool _isFileLockError(Object e) {
    if (e is! FileSystemException) return false;
    final code = e.osError?.errorCode;
    if (code == 32 || code == 33) return true;
    final msg = '${e.message} ${e.osError?.message ?? ''}'.toLowerCase();
    return msg.contains('lock failed') ||
        msg.contains('used by another process') ||
        msg.contains('locked a portion');
  }

  /// فتح الصندوق مع إعادة محاولة قصيرة لو الملف مقفول من عملية تانية.
  static Future<Box> _openWithLockRetry(String boxName, List<int> key) async {
    const maxAttempts = 6;
    for (var attempt = 1;; attempt++) {
      try {
        return await Hive.openBox(
          boxName,
          encryptionCipher: HiveAesCipher(key),
        );
      } catch (e) {
        if (!_isFileLockError(e) || attempt >= maxAttempts) rethrow;
        await Future.delayed(Duration(milliseconds: 250 * attempt));
      }
    }
  }

  // ✅ [FIX] يمنع فتح نفس الصندوق (بالاسم) أكثر من مرة بالتوازي. بعد أن
  // أصبحت initTheme()، initLocale()، و _initStorageAfterAppReady() تعمل
  // كلها بالتوازي فور runApp() بدل التتابع، أصبح من الممكن فعلياً أن
  // يستدعي أكثر من مسار openBox('settings_box') في نفس اللحظة تقريباً —
  // وHive لا يحمي تلقائياً من فتح نفس الصندوق غير المفتوح بعد بالتوازي.
  // بلا هذا القفل: قد يتزامن استدعاءان مع مسار "تلف البيانات" فيتسابقا
  // على حذف/إعادة إنشاء نفس الصندوق. هذا القفل يضمن أن كل الاستدعاءات
  // المتزامنة لنفس الاسم تنتظر نتيجة عملية فتح واحدة فقط وتتقاسمها.
  //
  // ✅ [FIX] بفضل هذا القفل، أي صندوق يفتحه أكثر من نقطة إقلاع (auth_box
  // في main.dart وsplash_screen.dart معاً) لا يُفتح فعلياً إلا مرة واحدة —
  // أياً منهما يصل أولاً يبدأ الفتح الحقيقي والآخر ينضم لنفس الـ Future.
  // هذا سمح بحذف الفتح الصريح المكرر تماماً (settings_box, downloads_box)
  // من main.dart حيث يملكه مسار إقلاع آخر فعلياً (راجع التعليق في
  // main.dart)، مع إبقاء auth_box هناك لأن main.dart يحتاج مرجع الصندوق
  // نفسه لكتابة fcm_token.
  static final Map<String, Future<Box>> _openInFlight = {};

  static Future<Box> openBox(String boxName) {
    // صندوق مفتوح بالفعل بالكامل: لا حاجة لأي قفل، Hive نفسها تُرجع
    // المثيل المخزَّن فوراً.
    if (Hive.isBoxOpen(boxName)) {
      return Future.value(Hive.box(boxName));
    }
    return _openInFlight.putIfAbsent(
      boxName,
      () => _openBoxInternal(boxName).whenComplete(() {
        _openInFlight.remove(boxName);
      }),
    );
  }

  /// الدالة الرئيسية: فتح أي صندوق بنظام التشفير
  ///
  /// ✅ [FIX] لم نعد نحذف الصندوق إلا في حالة تلف/عدم تطابق فعلي مؤكد
  /// (أي أن Hive.openBox رفض المفتاح فعلاً). إن كانت المشكلة أساساً أننا
  /// لم نستطع حتى الحصول على مفتاح (StorageKeyUnavailableException)، لا
  /// نحذف شيئاً — نرفع الخطأ للمستدعي ليقرر (مثال: عرض شاشة "إعادة
  /// المحاولة" بدل تسجيل خروج المستخدم أو تحطم التطبيق). كما أن مسار
  /// الاستعادة نفسه أصبح محمياً بـ try/catch منفصل حتى لا يتسبب فشله في
  /// كراش غير معالج يصعد إلى main() (وهو بالضبط ما ظهر في تقرير
  /// Crashlytics على السطر 44 القديم).
  static Future<Box> _openBoxInternal(String boxName) async {
    // ✅ [FIX - HiveError: You need to initialize Hive] أي فتح صندوق لازم
    // يستنى تهيئة Hive الأول. كان initTheme()/initLocale() (main.dart) وطلبات
    // الشبكة المبكرة (ApiClient → auth_box) بتفتح الصندوق بالتوازي مع
    // _initStorageAfterAppReady() وبتسبقها، فيفشل الفتح وHive.homePath لسه null.
    // ensureInitialized() بتتنفّذ مرة واحدة والكل بيتشارك نفس الـ Future.
    // برّه الـ try عمدًا: فشل التهيئة مش "تلف صندوق" ومايمرّش على مسار الحذف.
    await ensureInitialized();
    try {
      final key = await _getKey();
      return await _openWithLockRetry(boxName, key); // مشفّر + retry للقفل
    } on StorageKeyUnavailableException catch (e, st) {
      CrashReporter.instance.recordError(
        e,
        st,
        reason: 'Encryption key temporarily unavailable for box: $boxName (data preserved, not deleted)',
        fatal: false,
      );
      // لا نحذف الصندوق — البيانات سليمة، فقط غير متاحة مؤقتاً. نعيد رمي
      // الخطأ حتى يتعامل معه المستدعي (main.dart) بلطف بدل تسجيل الخروج
      // أو تحطم التطبيق.
      rethrow;
    } on FileSystemException catch (e, st) {
      // 🗄️ [FIX] خطأ ملفات/نظام تشغيل (قفل من عملية تانية بعد استنفاد المحاولات،
      // صلاحيات، قرص ممتلئ...) مش تلف بيانات: الصندوق سليم، فمنمسحوش أبدًا.
      // (كان الـ catch العام بيعتبره "تلف" ويمسح settings_box.)
      CrashReporter.instance.recordError(
        e,
        st,
        reason: 'Box file unavailable, data preserved (not deleted): $boxName'
            '${_isFileLockError(e) ? ' [locked by another process]' : ''}',
        fatal: false,
      );
      rethrow;
    } on HiveError catch (e, st) {
      // ✅ [FIX] "Hive لم تُهيَّأ" مش تلف بيانات أبدًا: لا نحذف الصندوق (كان
      // ممكن يمسح auth_box السليم لو الـ init خلص بين الفتح الفاشل والمسح).
      // نسجّل ونرفع الخطأ للمستدعي.
      if (e.message.contains('initialize Hive')) {
        CrashReporter.instance.recordError(
          e,
          st,
          reason: 'Hive not initialized when opening box: $boxName (data preserved, not deleted)',
          fatal: false,
        );
        rethrow;
      }
      return _recoverCorruptedBox(boxName, e, st);
    } catch (e, st) {
      return _recoverCorruptedBox(boxName, e, st);
    }
  }

  /// مسار استعادة الصندوق التالف (حذف + إعادة إنشاء) — منقول كما هو من الـ
  /// catch العام السابق بدون تغيير في السلوك.
  static Future<Box> _recoverCorruptedBox(
      String boxName, Object e, StackTrace st) async {
    {
      // هذا يعني أن المفتاح تم الحصول عليه فعلاً لكن Hive فشل في فتح/فك
      // تشفير الصندوق — هذه هي الحالة الحقيقية لتلف البيانات أو عدم
      // تطابق المفتاح، وهنا فقط يكون حذف الصندوق وإعادة إنشائه منطقياً.
      CrashReporter.instance.recordError(
        e,
        st,
        reason: 'Hive failed to open/decrypt box (treated as corrupted): $boxName',
        fatal: false,
      );
      try {
        await Hive.deleteBoxFromDisk(boxName);
        final key = await _getKey();
        return await Hive.openBox(
          boxName,
          encryptionCipher: HiveAesCipher(key),
        );
      } catch (e2, st2) {
        // ✅ [FIX] مسار الاستعادة نفسه محمي الآن. فشل هنا يُسجَّل ويُرفع
        // كخطأ عادي بدل الانفجار كاستثناء غير معالج في main() (وهو ما
        // كان يظهر كـ Fatal Exception في Crashlytics).
        CrashReporter.instance.recordError(
          e2,
          st2,
          reason: 'Recovery attempt also failed for box: $boxName',
          fatal: false,
        );
        rethrow;
      }
    }
  }

  // ==========================================================
  // دوال حفظ البيانات (للأوفلاين)
  // ==========================================================

  // 1. حفظ واسترجاع رقم الهاتف (للعلامة المائية - وصول سريع)
  static Future<void> saveUserPhone(String phone) async {
    final box = await openBox('auth_box');
    await box.put('user_phone_watermark', phone);
  }

  // 2. حفظ واسترجاع معلومات التواصل (واتساب / تليجرام - وصول سريع)
  static Future<void> saveContactInfo({required String whatsapp, required String telegram}) async {
    final box = await openBox('settings_box');
    await box.put('contact_whatsapp', whatsapp);
    await box.put('contact_telegram', telegram);
  }

  static Future<Map<String, String?>> getContactInfo() async {
    final box = await openBox('settings_box');
    return {
      'whatsapp': box.get('contact_whatsapp'),
      'telegram': box.get('contact_telegram'),
    };
  }
}
