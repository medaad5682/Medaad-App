// 🛡️ إعدادات فحوصات الأمان القابلة للتحكم من لوحة السوبر أدمن (صفحة «فحوصات
// أمان Windows») من غير تحديث للتطبيق.
//
// الترتيب (أي مستوى يفشل ننزل للي تحته، ولا شيء هنا يرمي استثناء):
//   1) آخر رد ناجح من السيرفر (/api/windows/public/get-security-config)
//   2) الافتراضي المدمج [_defaults]: كل الفحوصات مفعّلة وتقاريرها شغّالة
//      (الاستثناء الوحيد: «منع التشغيل لو الجهاز رفض الوضع الحصري» مقفول).
//
// 🔒 عمدًا مفيش كاش محلي على الديسك: ملف قابل للتعديل على جهاز الطالب كان
// هيبقى أسهل طريقة لتعطيل الفحوصات. لو السيرفر مردّش في أول فتحة، الافتراضي
// (كله مفعّل) هو اللي بيشتغل، وبعدين التحديث الدوري بيصلّحها لما السيرفر يرد.
//
// كل فحص له مفتاحين مستقلين:
//   enabled → true: الفحص شغّال ويحجب لو اكتشف. false: ما بيحجبش.
//   report  → true: بيبعت تقرير عند الاكتشاف.
//   enabled=✗ + report=✓ = «مراقبة فقط» (الفحص بيشتغل ويبلّغ من غير حجب).
//   enabled=✗ + report=✗ = الفحص مبيتنفّذش أصلًا.
// ومفتاحين عامين: reportOnly (لا حجب إطلاقًا) و reportsEnabled (لا تقارير إطلاقًا).
//
// ⚠️ الـ ids لازم تطابق lib/content/windowsSecurityConfigHelper.js في الباك إند.
library;

import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../../constants/api_constants.dart';
import '../api_client.dart';
import 'security_log.dart';

class SecurityConfig {
  SecurityConfig._();
  static final SecurityConfig instance = SecurityConfig._();

  static const Duration _requestTimeout = Duration(seconds: 5);

  /// أقصى انتظار للجلب الأول قبل ما الفحوصات تكمّل بالافتراضي.
  static const Duration _firstLoadMaxWait = Duration(seconds: 6);

  /// تحديث دوري أثناء التشغيل (عشان أي تعديل من اللوحة يوصل من غير إعادة فتح).
  static const Duration _refreshEvery = Duration(minutes: 15);

  /// الافتراضي المدمج: (enabled, report). لازم يطابق defaults في الباك إند.
  static const Map<String, (bool, bool)> _defaults = <String, (bool, bool)>{
    'vm_dart': (true, true),
    'vm_native': (true, true),
    'debugger': (true, true),
    'frida': (true, true),
    'untrusted_module': (true, true),
    'api_hook': (true, true),
    'code_injection': (true, true),
    'check_failure': (true, true),
    'capture_protection': (true, true),
    'known_tool': (true, true),
    'known_tool_hc': (true, true),
    'integrity_recheck': (true, true),
    'virtual_audio': (true, true),
    'exclusive_audio': (true, true),
    // الاستثناء الوحيد من «كله مفعّل»: منع التشغيل عند رفض الوضع الحصري.
    'exclusive_audio_required': (false, false),
    // 🔊 حارس الـ under-runs: لو الصوت الحصري بيقطّع (WASAPI under-run متكرر)
    // ينزل لبروفايل صوت تاني تلقائيًا. تقدر تقفله من اللوحة من غير إصدار جديد.
    'audio_underrun_guard': (true, true),
    // 🔒 جلسة Remote Desktop: إشارة قطعية، مفعّل افتراضيًا.
    'remote_session': (true, true),
    // 🔒 إدخال محقون: إشارة ضعيفة (ممكن تعريفات ماوس/touchpad شرعية تحقن إدخال)،
    // فمراقبة فقط افتراضيًا (مفعّل ✗ + تقارير ✓) لحد ما تراجع التقارير وتفعّله.
    'remote_input': (false, true),
    'focus_guard': (true, false),
    'proxy_pid': (true, true),
    'proxy_tls': (true, false),
    'device_fingerprint': (true, false),
    // 🔒 [إضافة] thread بعنوان بداية برّه أي موديول معروف (كود manual-mapped).
    // ⚠️ مفعّل افتراضيًا بطلب منك رغم عدم وجود بيانات false-positive حقيقية
    // لسه — راجع التقارير بانتظام أول فترة (event foreign_thread) وجاهز
    // تقفله من لوحة التحكم (enabled=false) فورًا لو بانت false positives.
    // (بعد تحسين الدقة: الـ MEM_IMAGE الموثوق بيتتجاهل، والإشارة لازم تتأكد في فحصين
    // متتاليين، والحجب القوي `instrumentation_confirmed` بيتحكم فيه نفس المفتاح ده.)
    'foreign_thread': (true, true),
    // 🔒 [تطوير ١] إشعار فوري (LdrRegisterDllNotification) لنفس فكرة
    // untrusted_module، بس الفحص جوّه الكولباك *أضيق عمدًا* (مسار/اسم بس، بلا
    // IsModuleSigned — خطر deadlock لو عملنا I/O جوّه loader lock ويندوز).
    // يعني أي DLL موقّع بتوقيع صالح (حتى لو ناشر مش معروف) بياخد عفو تلقائي في
    // untrusted_module العادي، لكن **مش هنا** — فده احتمال false-positive حقيقي
    // وأعلى من untrusted_module نفسه، مش مجرد نفس الفحص بتوقيت مختلف.
    // ⚠️ مفعّل افتراضيًا بطلب منك رغم كده (زي foreign_thread بالظبط) — راجع
    // تقارير event=dll_notify بانتظام أول فترة، وجاهز تقفله من لوحة التحكم
    // (enabled=false) فورًا لو بانت false positives (أوفرلايز موقّعة بتوقيع مش
    // في الماركرز المعروفة أرشح احتمال يحصل).
    'dll_notify': (true, true),
    // 🔒 [تطوير ٢ - تحديث] العملية الأب: ترقية من "مدعِّم بس" لحجب فوري مستقل
    // (راجع السبب في security_error_codes.dart: suspiciousParent). "unknown"
    // (الأب خلص/مقدرناش نوصله) عمره ما بيدخل هنا أصلًا — الشرط على suspicious
    // بس، فالطالب العادي (فاتح من الـexe الطبيعي) مش متأثر خالص.
    'parent_process': (true, true),
    // 🔒 [الفحوصات البنيوية - خطة الحماية] مفعّلة افتراضيًا (مفعّل ✓ + تقارير ✓) بطلب
    // منك. الإشارة بتدخل في تجميع الفئات (SecurityPolicy.minIndependentCategories)
    // وفئتين مختلفتين في نفس الفحص = حجب لاصق؛ فئة واحدة لوحدها بتتسجّل وتتبلّغ بس
    // (الاستثناء: structural_watchdog بيحجب لوحده لو المراقب وقف).
    // ⚠️ الـbaseline اتقاس على جهاز واحد (Hyper-V بدون AV) — راجع التقارير
    // (would_block / structural_memory) على أجهزة فيها antivirus وقارئات شاشة وRDP،
    // وأي مفتاح يطلّع false positive تقدر تحوّله «مراقبة فقط» من لوحة التحكم.
    // ⚠️ الـids دي لازم تتضاف في lib/content/windowsSecurityConfigHelper.js في الباك
    // إند بنفس الأسماء وبنفس الافتراضي (لو مش موجودة هناك الافتراضي اللي هنا هو
    // اللي بيشتغل، ولو موجودة بقيمة مختلفة قيمة الباك إند هي اللي بتكسب).
    //  structural_memory   : MEM_MAPPED تنفيذي + PE في ذاكرة مش image
    //  export_hooks        : hook على أي export في ntdll/kernelbase/kernel32/user32/win32u
    //  text_integrity      : .text/exec في موديولات التطبيق مقابل الملف على القرص
    //  structural_names    : أسماء threads/pipes (مؤيّد، مش بنيوي)
    //  structural_watchdog : نبض/تشغيل thread المراقبة البنيوي (fail-closed)
    'structural_memory': (true, true),
    'export_hooks': (true, true),
    'text_integrity': (true, true),
    'structural_names': (true, true),
    'structural_watchdog': (true, true),
    // 🔒 [فحص حاملي الـ handles] عمليات خارجية ماسكة handle علينا بصلاحيات حقن (مؤكَّدة في
    // لقطتين). مؤيّد في فئة env: بيتجمّع مع إشارة من فئة تانية (ذاكرة/threads/تعديل كود)
    // لحجب، ومش بيحجب لوحده (AV/EDR وأدوات شرعية ممكن تفتح handles كده).
    'handle_holders': (true, true),
    // 🔒 [شاشة إضافية] أكتر من شاشة نشطة (HDMI / بروجكتر / Duplicate) = حجب
    // بكود 0xE1FC. شاشة واحدة (لابتوب أو مكتبي) عمرها ما بتتحجب، وعدد كروت الشاشة
    // مش بيدخل في الحساب. مش لاصق: بيتفك أول ما الشاشة الإضافية تتفصل. تقدر
    // تحوّله «مراقبة فقط» (enabled=false + report=true) من لوحة التحكم، أو تضيف
    // الـ id ده في windowsSecurityConfigHelper.js في الباك إند بنفس الافتراضي.
    'extra_display': (true, true),
    // 🔒 [Second screen only] شاشة داخلية مُطفأة + الشغل على الكابل بس = حجب
    // بكود 0xE201. مستقل عن extra_display. مفعّل افتراضيًا؛ قفله من السيرفر
    // (enabled=false) بيخلّي الطلاب بدوك + غطاء مقفول يشتغلوا عادي.
    'internal_display_off': (true, true),
  };

  Map<String, bool> _enabled = <String, bool>{
    for (final e in _defaults.entries) e.key: e.value.$1,
  };
  Map<String, bool> _report = <String, bool>{
    for (final e in _defaults.entries) e.key: e.value.$2,
  };
  bool _reportOnly = false;
  bool _reportsEnabled = true;
  int _version = -1;
  bool _loadedFromServer = false;

  /// بيزيد كل ما الإعدادات الفعّالة تتغيّر فعلًا (SecurityMonitor بيسمعه عشان
  /// يفك الحجب اللاصق لو الفحص اتقفل).
  final ValueNotifier<int> changes = ValueNotifier<int>(0);

  final Completer<void> _firstLoad = Completer<void>();
  Future<void>? _inflight;
  Timer? _timer;
  bool _started = false;

  // ── القراءة ──────────────────────────────────────────────────────────────

  /// الفحص مفعّل (يحجب)؟ — الـ id غير المعروف = مفعّل (الافتراضي الآمن).
  bool enabled(String id) => _enabled[id] ?? true;

  /// التقارير شغّالة للفحص ده (مع المفتاح العام)؟
  bool reports(String id) => _reportsEnabled && (_report[id] ?? true);

  /// المفتاح العام للتقارير (للأحداث اللي مش تابعة لفحص معيّن).
  bool get reportsEnabled => _reportsEnabled;

  /// الوضع الشامل «بدون حجب».
  bool get reportOnly => _reportOnly;

  /// هل الفحص ده بيحجب فعلًا (مفعّل + مفيش وضع مراقبة شامل)؟
  bool enforce(String id) => enabled(id) && !_reportOnly;

  /// هل الفحص بيتنفّذ أصلًا (للحجب أو للمراقبة)؟ false = متوقف تمامًا.
  bool runs(String id) => enabled(id) || reports(id);

  /// تخلص بعد أول محاولة جلب (نجحت أو فشلت أو انتهت مهلتها). مفيش انتظار أكتر
  /// من [_firstLoadMaxWait] أبدًا. بتبدأ الجلب لو لسه ما بدأش.
  Future<void> get ready {
    start();
    return _firstLoad.future.timeout(_firstLoadMaxWait, onTimeout: () {});
  }

  // ── الجلب ────────────────────────────────────────────────────────────────

  /// بيبدأ الجلب الأول فورًا + التحديث الدوري. آمن للاستدعاء أكتر من مرة.
  void start() {
    if (_started) return;
    _started = true;
    unawaited(refresh());
    _timer = Timer.periodic(_refreshEvery, (_) => unawaited(refresh()));
  }

  /// يجيب الإعدادات من السيرفر. لا يرمي أبدًا. نداء واحد في المرة.
  Future<void> refresh() {
    final running = _inflight;
    if (running != null) return running;
    final f = _fetch().whenComplete(() => _inflight = null);
    _inflight = f;
    return f;
  }

  Future<void> _fetch() async {
    try {
      final response = await ApiClient.bare
          .get(
            '${ApiConstants.apiUrl}/public/get-security-config',
            queryParameters: {'t': DateTime.now().millisecondsSinceEpoch},
            options: Options(
              sendTimeout: _requestTimeout,
              receiveTimeout: _requestTimeout,
            ),
          )
          .timeout(_requestTimeout);

      dynamic data = response.data;
      if (data is String) data = jsonDecode(data);
      if (response.statusCode == 200 && data is Map && data['success'] == true) {
        _apply(data);
      } else {
        SecurityLog.write('config',
            'fetch rejected status=${response.statusCode} -> keeping ${_loadedFromServer ? 'last server config' : 'built-in defaults'}');
      }
    } catch (e) {
      SecurityLog.write('config',
          'fetch failed ($e) -> keeping ${_loadedFromServer ? 'last server config' : 'built-in defaults'}');
    } finally {
      if (!_firstLoad.isCompleted) _firstLoad.complete();
    }
  }

  void _apply(Map data) {
    final checks = data['checks'];
    final en = <String, bool>{};
    final rp = <String, bool>{};
    for (final entry in _defaults.entries) {
      final c = checks is Map ? checks[entry.key] : null;
      final e = c is Map ? c['enabled'] : null;
      final r = c is Map ? c['report'] : null;
      en[entry.key] = e is bool ? e : entry.value.$1;
      rp[entry.key] = r is bool ? r : entry.value.$2;
    }
    final reportOnly = data['report_only'] == true;
    final reportsEnabled = data['reports_enabled'] != false;
    final v = data['version'];
    final version = v is num ? v.toInt() : 0;

    final changed = !_loadedFromServer ||
        reportOnly != _reportOnly ||
        reportsEnabled != _reportsEnabled ||
        !mapEquals(en, _enabled) ||
        !mapEquals(rp, _report);

    _enabled = en;
    _report = rp;
    _reportOnly = reportOnly;
    _reportsEnabled = reportsEnabled;
    _version = version;
    _loadedFromServer = true;

    SecurityLog.write('config', 'loaded ${describe()}');
    if (changed) changes.value++;
  }

  // ── للوج ─────────────────────────────────────────────────────────────────

  /// ملخّص الإعدادات الفعّالة (بس اللي مختلف عن الافتراضي، عشان اللوج يفضل قصير).
  String describe() {
    final enabledDiff = <String>[];
    final reportDiff = <String>[];
    for (final entry in _defaults.entries) {
      final id = entry.key;
      final en = _enabled[id] ?? true;
      final rp = _report[id] ?? true;
      if (en != entry.value.$1) enabledDiff.add('$id=$en');
      if (rp != entry.value.$2) reportDiff.add('$id=$rp');
    }
    return 'source=${_loadedFromServer ? 'server' : 'defaults'} version=$_version '
        'reportOnly=$_reportOnly reportsEnabled=$_reportsEnabled '
        'enabledDiff=[${enabledDiff.join(',')}] reportDiff=[${reportDiff.join(',')}]';
  }
}
