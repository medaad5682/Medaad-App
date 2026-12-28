// 🔒 [المرحلة 2] واجهة Dart لفحوصات الأمان native اللي في الـ runner (C++):
//  • runSecurityChecks    — debugger + الموديولات (DLL غريب / Frida) + VM (CPUID/GPU)
//  • getHardwareFingerprint — بصمة عتاد (SHA-256 مملّح، مفيش قيم خام)
//  • getHardeningStatus   — ملخّص إعدادات تحصين العملية اللي اتطبّقت
//  • ensureDeviceId / getDeviceId / setFallbackId — معرّف الجهاز بيتخزّن مشفّر
//    جوّه الـ runner (C++) ومابيتحفظش في Dart (راجع windows_device_id.dart)
//
// كل الدوال بترجّع null عند أي فشل (runner قديم من غير الـ method، أو timeout)،
// والمستدعي بيرجع لفحوصات Dart القديمة (fail-open) بدل ما يوقف حاجة.
library;

import 'dart:async';

import 'package:flutter/services.dart';

/// 🔒 [بند 2] نتيجة المسح الخفيف لمناطق الذاكرة الخاصة القابلة للتنفيذ.
class ExecPrivateScan {
  const ExecPrivateScan({
    required this.execPrivate,
    required this.rwxPrivate,
    required this.rwxPrivateKb,
  });

  /// كل المناطق القابلة للتنفيذ (RX + RWX + ...) — نفس معنى [NativeCheckResult.execPrivate].
  final int execPrivate;
  final int rwxPrivate;
  final int rwxPrivateKb;
}

class NativeCheckResult {
  const NativeCheckResult({
    required this.debugger,
    required this.debuggerSignal,
    required this.frida,
    required this.fridaModule,
    required this.untrustedName,
    required this.untrustedPath,
    required this.moduleCount,
    required this.vmSignal,
    this.hookSignal = '',
    this.hookInfo = '',
    this.hookSignalOwners = '',
    this.hookInfoOwners = '',
    this.hookLatchedOwners = '',
    this.hookLatched = '',
    this.hookLatchedHits = 0,
    this.hookWatchdogActive = false,
    this.hookWatchdogBeat = 0,
    this.execPrivate = 0,
    this.rwxPrivate = 0,
    this.rwxPrivateKb = 0,
    this.foreignThreadSignal = '',
    this.foreignThreadPath = '',
    this.foreignThreadLatched = false,
    this.handleHolders = 0,
    this.handleHoldersFirst = '',
    this.handleHoldersInfo = '',
    this.liveRipSignal = '',
    this.liveRipPending = '',
    this.dllNotifyUntrustedName = '',
    this.dllNotifyUntrustedPath = '',
    this.dllNotifyUntrustedCount = 0,
    this.dllNotifyTotalCount = 0,
    this.dllGroupHit = '',
    this.mappedLatchedThread = '',
    this.dllNotifyActive = false,
    this.parentProcessName = '',
    this.parentProcessPath = '',
    this.parentProcessSuspicious = false,
    this.parentProcessUnknown = false,
    this.parentProcessNotAllowed = false,
    this.foreignThreadDiag = '',
    this.buildId = '',
    this.structuralActive = false,
    this.structuralBeat = 0,
    this.nonImageExecAllocs = 0,
    this.nonImageExecKb = 0,
    this.mappedExecAllocs = 0,
    this.mappedExecKb = 0,
    this.peNonImageExec = 0,
    this.peNonImageFirst = '',
    this.fridaThreadNames = 0,
    this.fridaThreadNamesFirst = '',
    this.fridaPipes = 0,
    this.exportHooks = '',
    this.exportHooksCount = 0,
    this.exportHooksInfo = 0,
    this.textMismatch = '',
    this.textMismatchCount = 0,
    this.structuralDiag = '',
    this.structuralDetail = '',
  });

  final bool debugger;
  final String debuggerSignal;
  final bool frida;
  final String fridaModule;
  final String untrustedName;
  final String untrustedPath;
  final int moduleCount;
  final String vmSignal;

  /// 🔒 [المرحلة 2 - ٢] "patch:<func>" / "eat:<func>" أو فاضي. ممكن تتفصل
  /// بفواصل لو أكتر من دالة حساسة اتعمل عليها hook ("patch:A,eat:B,+2").
  final String hookSignal;

  /// 🔒 [توسعة فحص الـ hooks] نفس الصيغة للدوال اللي الـ AV/EDR بتعمل عليها hooks
  /// شرعية (ذاكرة/عمليات/ملفات/registry...). للتشخيص فقط — **مش بتتحجب عليها**.
  final String hookInfo;

  /// 🔒 أصحاب الـ hooks: الموديول اللي القفزة رايحة له + اسم الشركة من Version Info،
  /// مفصولين بـ ";" ("avghookx.dll(AVG Technologies);+1"). "private-memory" =
  /// العنوان مش في أي موديول (غالبًا trampoline محقون = مش AV). فاضي = مش معروف.
  /// [hookSignalOwners] للحرجة (لقطة لحظية)، [hookInfoOwners] لغير الحرجة،
  /// [hookLatchedOwners] للـ latch الدايم.
  final String hookSignalOwners;
  final String hookInfoOwners;
  final String hookLatchedOwners;

  /// 🔒 [تقوية فحص الـ hooks] آخر ما سجّله المراقب المستمر (thread native كل
  /// ~120-280ms) من hooks على دوال حرجة، بنفس صيغة [hookSignal]. **دايم**: بيفضل
  /// ظاهر حتى لو الـ hook اتشال بعد ما اتركّب (عكس [hookSignal] اللي لقطة لحظية).
  /// فاضي = مفيش hook اتلقط من أول تشغيل المراقب.
  final String hookLatched;

  /// كام مرة المراقب لقط hook (مؤشر استمراريته).
  final int hookLatchedHits;

  /// false = thread المراقب ما اشتغلش (fail-open، بيتسجّل في اللوج مرة واحدة).
  final bool hookWatchdogActive;

  /// عدّاد نبض المراقب. ثابت في فحصين متتاليين = المراقب اتوقّف (suspend/kill).
  final int hookWatchdogBeat;

  /// 🔒 [المرحلة 2 - ٣] مناطق الذاكرة الخاصة القابلة للتنفيذ (الكل / RWX / حجم RWX).
  final int execPrivate;
  final int rwxPrivate;
  final int rwxPrivateKb;

  /// 🔒 [إضافة] "thread:<hex>" لو لقينا thread بعنوان بداية برّه أي موديول
  /// معروف (كود manual-mapped، زي حقن Frida الافتراضي)، أو فاضي.
  final String foreignThreadSignal;

  /// مسار الملف لو نوع الـ thread الغريب `image` (فاضي غير كده).
  final String foreignThreadPath;

  /// 🔒 [تقوية الـ threads] true = native أكّد thread (بدايته private) بفحصين من thread
  /// المراقبة أو إن الكود لسه موجود بعد ما الـ thread خلص، وعمله latch دايم. مؤكَّد فورًا.
  final bool foreignThreadLatched;

  /// 🔒 [فحص حاملي الـ handles] عدد العمليات الخارجية (مش الأب/ويندوز/مجلد التطبيق/
  /// الموثوق) الماسكة handle علينا بصلاحيات حقن ومؤكَّدة في لقطتين متتاليتين.
  /// [handleHoldersFirst] = `<name>(<pid>):0x<access>`. [handleHoldersInfo] = تشخيص.
  final int handleHolders;
  final String handleHoldersFirst;
  final String handleHoldersInfo;

  /// 🔒 [بند 3] عيّنة حيّة من RIP/EIP (SuspendThread → GetThreadContext): thread
  /// عنوان بدايته المسجّل شرعي (ntdll/kernel32/kernelbase) لكن RIP الحالي في
  /// ذاكرة MEM_PRIVATE برّه كل الموديولات. `rip:<allocation-base hex>:private`.
  /// [liveRipSignal] = اتلقط في عيّنتين متتاليتين في native (مؤكَّد، دايم)،
  /// [liveRipPending] = أول رصد بس. فاضي = سليم / مقدرناش نحكم.
  final String liveRipSignal;
  final String liveRipPending;

  /// 🔒 [تطوير ١] لقطة من LdrRegisterDllNotification (مسجّل في main()، مستقل
  /// تمامًا عن توقيت الفحص الدوري ده). أول موديول untrusted اتبلّغ عنه منذ
  /// إقلاع العملية، أو فاضي. ⚠️ فحص مبسّط (مسار/اسم بس، بلا توقيع) — راجع
  /// التعليق في native_checks.h.
  final String dllNotifyUntrustedName;
  final String dllNotifyUntrustedPath;

  /// كام موديول untrusted اتبلّغ عنه من أول تشغيل التطبيق (مش بس آخر فحص).
  final int dllNotifyUntrustedCount;

  /// كل الموديولات اللي الكولباك اتنادى عليها (تشخيص/فحص صحة الآلية نفسها).
  final int dllNotifyTotalCount;

  /// false = الـAPI مش متاحة (ويندوز قديم جدًا) أو التسجيل فشل: fail-open.
  final bool dllNotifyActive;

  /// 🔒 بصمة مجموعة DLLs: 3 من (lz32 / cabinet / wininet / winhttp) اتحمّلوا خلال
  /// ثانية واحدة (latched). مؤيّد ضعيف بس (فئة env)، **مش حاجب لوحده أبدًا**.
  /// فاضي = الشرط ما اتحققش. الصيغة: `lz32+cabinet+wininet`.
  final String dllGroupHit;

  /// 🔒 أول thread بدايته في MEM_MAPPED *تنفيذية* ومؤكَّد بـ latch منفصل في native
  /// (`thread:<hex>:mapped`) أو فاضي. حقل مستقل عن [foreignThreadSignal] عمدًا:
  /// بيتعدّ كفئة threads (مؤيّد) حسب [SecurityPolicy.mappedLatchedThreadEnforced].
  final String mappedLatchedThread;

  /// 🔒 [تطوير ٢] العملية الأب — إشارة **مؤيّدة بس**، عمدًا بلا حجب مستقل بيها.
  final String parentProcessName;
  final String parentProcessPath;

  /// true = الاسم من قايمة ضيقة (أدوات حقن فريدا بس). مساحة FP حقيقية لو
  /// استُخدمت لوحدها (cmd/PowerShell/Terminal launchers شرعية)، فبتتدمج بس
  /// كمؤيّد في instrumentation_confirmed.
  final bool parentProcessSuspicious;

  /// true = العملية الأب خلصت أو مقدرناش نوصلها (شائع جدًا وطبيعي).
  final bool parentProcessUnknown;

  /// 🔒 [allowlist] true = الأب معروف *ومش* explorer.exe الأصلي ولا نفس الـexe.
  /// (الـexe / shortcut / pin to start / pin to taskbar / pin to desktop كلها
  /// بتعدّي من explorer.exe). unknown عمره ما بيبقى not-allowed (fail-open).
  final bool parentProcessNotAllowed;

  /// 🔒 [المرحلة ٠ - تشخيص] عدّادات فحص الـ foreign thread (أو `early:<reason>`)
  /// ومعرّف البناء. لو الفحص مقدرش يفتح/يستعلم عن *أي* thread بتبدأ بـ `BLIND:`.
  final String foreignThreadDiag;
  final String buildId;

  /// 🔒 [المرحلة ١ - فحوصات بنيوية] (structural_checks.cpp في الـ runner).
  /// false = thread المراقبة ما اشتغلش. [structuralBeat] ثابت = المراقب اتوقّف.
  final bool structuralActive;
  final int structuralBeat;

  /// ذاكرة تنفيذية غير مربوطة بملف (MEM_PRIVATE + MEM_MAPPED): آخر قيمة.
  final int nonImageExecAllocs;
  final int nonImageExecKb;

  /// MEM_MAPPED التنفيذية بس (peak). في بيانات الفحص: baseline = 0، Frida = 3
  /// allocations (~34MB). الأقوى بنيويًا لأن الأجهزة العادية نادرًا بيبقى فيها.
  final int mappedExecAllocs;
  final int mappedExecKb;

  /// allocations غير image فيها PE header + صفحات تنفيذية (كود محمّل يدويًا): peak.
  final int peNonImageExec;
  final String peNonImageFirst;

  /// مؤيّدين بس (أسماء): threads باسم gum-js-loop/gmain/gdbus/pool-*، pipes frida-*.
  final int fridaThreadNames;
  final String fridaThreadNamesFirst;
  final int fridaPipes;

  /// exports في ntdll/kernelbase/kernel32/user32/win32u متعدّلة بقفزة لذاكرة مش
  /// image (latched). [exportHooksInfo] = تعديلات تانية (AV/EDR): تشخيص بس.
  final String exportHooks;
  final int exportHooksCount;
  final int exportHooksInfo;

  /// صفحات تنفيذية في موديولات مجلد التطبيق مختلفة عن الملف على القرص (latched بعد
  /// تأكيد في pass مرتين). بيغطّي كود الفاحص نفسه كمان (الـ exe).
  final String textMismatch;
  final int textMismatchCount;
  final String structuralDiag;

  /// 🩺 تفاصيل بلاغي export_hooks_info / text_mismatch (اسم الدالة، بايتات الذاكرة
  /// والقرص، وجهة القفزة، عدد البايتات المختلفة). بتتبعت في custom_keys مع البلاغ.
  final String structuralDetail;

  /// 🔒 [تحسين الدقة] النوع المستخرج من الإشارة (`thread:<hex>:<kind>`):
  /// `private` (MEM_PRIVATE ← توقيع manual mapping) / `image` / `mapped` /
  /// `unknown`. فاضي لو مفيش إشارة. صيغة قديمة من غير kind = `unknown`.
  String get foreignThreadKind {
    final parts = foreignThreadSignal.split(':');
    if (parts.length < 2 || parts.first != 'thread') return '';
    return parts.length >= 3 ? parts[2] : 'unknown';
  }

  /// عنوان البداية (hex) من الإشارة، أو فاضي.
  String get foreignThreadAddress {
    final parts = foreignThreadSignal.split(':');
    return parts.length >= 2 && parts.first == 'thread' ? parts[1] : '';
  }

  @override
  String toString() =>
      'debugger=$debugger(${debuggerSignal.isEmpty ? '-' : debuggerSignal}) '
      'frida=$frida(${fridaModule.isEmpty ? '-' : fridaModule}) '
      'untrusted=${untrustedName.isEmpty ? '-' : '$untrustedName @ $untrustedPath'} '
      'modules=$moduleCount vm=${vmSignal.isEmpty ? '-' : vmSignal} '
      'hook=${hookSignal.isEmpty ? '-' : hookSignal} '
      'hookInfo=${hookInfo.isEmpty ? '-' : hookInfo} '
      'hookBy=${hookSignalOwners.isEmpty ? '-' : hookSignalOwners}/${hookInfoOwners.isEmpty ? '-' : hookInfoOwners}/${hookLatchedOwners.isEmpty ? '-' : hookLatchedOwners} '
      'hookLatched=${hookLatched.isEmpty ? '-' : '$hookLatched(x$hookLatchedHits)'} '
      'hookWd=${hookWatchdogActive ? 'on' : 'OFF'} '
      'xmem=$execPrivate/rwx=$rwxPrivate(${rwxPrivateKb}KB) '
      'foreignThread=${foreignThreadSignal.isEmpty ? '-' : foreignThreadSignal}'
      '${foreignThreadPath.isEmpty ? '' : ' @ $foreignThreadPath'}'
      '${foreignThreadLatched ? ' (latched)' : ''} '
      'liveRip=${liveRipSignal.isEmpty ? (liveRipPending.isEmpty ? '-' : 'pending:$liveRipPending') : liveRipSignal} '
      'dllNotify=${dllNotifyActive ? '' : 'inactive:'}'
      '${dllNotifyUntrustedName.isEmpty ? '-' : dllNotifyUntrustedName}'
      '(total=$dllNotifyTotalCount,untrusted=$dllNotifyUntrustedCount) '
      'dllGroup=${dllGroupHit.isEmpty ? '-' : dllGroupHit} '
      'mappedLatch=${mappedLatchedThread.isEmpty ? '-' : mappedLatchedThread} '
      'parent=${parentProcessUnknown ? '?' : (parentProcessName.isEmpty ? '-' : parentProcessName)}'
      '${parentProcessSuspicious ? '!' : ''}'
      '${parentProcessNotAllowed ? '#notallowed' : ''} '
      'handleHolders=$handleHolders'
      '${handleHoldersFirst.isEmpty ? '' : '($handleHoldersFirst)'} '
      'hhInfo=[${handleHoldersInfo.isEmpty ? '-' : handleHoldersInfo}] '
      'ftDiag=[${foreignThreadDiag.isEmpty ? '-' : foreignThreadDiag}] '
      'struct=${structuralActive ? 'on' : 'OFF'} '
      'nonImgExec=$nonImageExecAllocs(${nonImageExecKb}KB) '
      'mappedExec=$mappedExecAllocs(${mappedExecKb}KB) '
      'peNonImg=$peNonImageExec${peNonImageFirst.isEmpty ? '' : '($peNonImageFirst)'} '
      'names=$fridaThreadNames pipes=$fridaPipes '
      'exportHooks=${exportHooks.isEmpty ? '-' : exportHooks}(info=$exportHooksInfo) '
      'textMismatch=${textMismatch.isEmpty ? '-' : textMismatch} '
      'build=${buildId.isEmpty ? '-' : buildId}';
}

/// 🔒 نتيجة فحص التحكم عن بُعد (راجع remote_control_check.h في الـ runner).
class RemoteControlStatus {
  const RemoteControlStatus({
    required this.remoteSession,
    required this.sessionProtocol,
    required this.inputMonitorActive,
    required this.injectedRecent,
    required this.injectedTotal,
  });

  /// التطبيق شغّال جوّه جلسة ويندوز بعيدة (RDP / Citrix / Enhanced Session).
  final bool remoteSession;

  /// console / rdp / ica / other:<n> / unknown
  final String sessionProtocol;

  /// مراقبة الإدخال المحقون شغّالة فعلًا (لو false مفيش حكم على الإدخال).
  final bool inputMonitorActive;

  /// ضغطات/عجلة ماوس محقونة في آخر نافذة العدّ (وإحنا النافذة الأمامية).
  final int injectedRecent;
  final int injectedTotal;

  @override
  String toString() =>
      'remote=$remoteSession($sessionProtocol) inputMonitor=$inputMonitorActive '
      'injected=$injectedRecent(total=$injectedTotal)';
}

/// 🔒 نتيجة فحص الشاشات (راجع display_check.h في الـ runner): عدد مسارات العرض
/// النشطة فقط. شاشة واحدة = 1 (حتى لو عند الطالب أكتر من كارت شاشة).
class DisplayConfigStatus {
  const DisplayConfigStatus({
    required this.ok,
    required this.activeCount,
    required this.cloned,
    required this.types,
    required this.internalOff,
  });

  /// الاستعلام نجح؟ false = مفيش حكم (fail-open).
  final bool ok;

  /// عدد الشاشات النشطة.
  final int activeCount;

  /// وضع Duplicate: شاشتين على نفس المصدر.
  final bool cloned;

  /// أنواع المخارج النشطة (مثلاً internal,hdmi). مفيش أي بيانات تعريفية.
  final String types;

  /// Second screen only: الشاشة الداخلية موجودة بس مُطفأة والشاشة النشطة الوحيدة
  /// خارجية.
  final bool internalOff;

  @override
  String toString() =>
      'displays=$activeCount clone=$cloned types=${types.isEmpty ? '-' : types} internalOff=$internalOff ok=$ok';
}

/// 🔒 [المرحلة 2 - ٦] نتيجة إعادة فحص سلامة الملفات أثناء التشغيل.
class IntegrityRecheck {
  const IntegrityRecheck({
    required this.status,
    required this.reason,
    required this.detail,
    required this.enforced,
  });

  /// ok / failed / not_configured
  final String status;
  final String reason;
  final String detail;

  /// true = الـ runner مبني بـ INTEGRITY_ENFORCE=1.
  final bool enforced;

  bool get failed => status == 'failed';
}

class HardwareFingerprint {
  const HardwareFingerprint({
    this.machineGuid,
    this.smbiosUuid,
    this.diskSerial,
    this.composite,
  });

  /// كل قيمة SHA-256 مملّح (32 حرف hex) أو null لو العنصر مش متاح.
  final String? machineGuid;
  final String? smbiosUuid;
  final String? diskSerial;
  final String? composite;

  /// شكل الإرسال للسيرفر (بنشيل الفاضي).
  Map<String, dynamic> toJson() => <String, dynamic>{
        'v': 1,
        if (machineGuid != null) 'machine_guid': machineGuid,
        if (smbiosUuid != null) 'smbios_uuid': smbiosUuid,
        if (diskSerial != null) 'disk_serial': diskSerial,
        if (composite != null) 'composite': composite,
      };
}

/// 🔒 حالة معرّف الجهاز المخزّن (مشفّر) في الـ runner. مابتحتويش المعرّف نفسه.
class DeviceIdStatus {
  const DeviceIdStatus({required this.active, required this.source});

  /// true = فيه معرّف متخزّن في native.
  final bool active;

  /// hardware / legacy-registry / random-session (أو فاضي).
  final String source;
}

/// 🔊 الـ Default Format الحقيقي لجهاز الإخراج الافتراضي (نفس اللي ظاهر في
/// Sound > Properties > Advanced)، مقروء من PKEY_AudioEngine_DeviceFormat.
class DeviceAudioFormat {
  final int channels;
  final int sampleRate;
  final int bits; // حجم الحاوية
  final int validBits;
  final bool isFloat;
  const DeviceAudioFormat({
    required this.channels,
    required this.sampleRate,
    required this.bits,
    required this.validBits,
    required this.isFloat,
  });

  /// قيمة `audio-channels` في mpv، أو null لو التخطيط مش مألوف
  /// (المتصل بيتخطّى البروفايل ده ويكمّل على الاحتياطي).
  String? get mpvChannels {
    switch (channels) {
      case 1:
        return 'mono';
      case 2:
        return 'stereo';
      case 6:
        return '5.1';
      case 8:
        return '7.1';
      default:
        return null;
    }
  }

  /// قيمة `audio-format` في mpv، أو null لو الصيغة مش مدعومة عندنا.
  String? get mpvFormat {
    if (isFloat) {
      if (bits == 32) return 'float';
      if (bits == 64) return 'double';
      return null;
    }
    switch (bits) {
      case 16:
        return 's16';
      case 24:
        return 's24';
      case 32:
        return 's32';
      default:
        return null;
    }
  }

  @override
  String toString() =>
      '${channels}ch ${isFloat ? 'float' : 'pcm'}$bits(valid=$validBits) @${sampleRate}Hz';
}

class NativeSecurity {
  NativeSecurity._();

  static const MethodChannel _channel =
      MethodChannel('medaad/windows_security');

  static String _str(Object? v) => v is String ? v : '';
  static int _int(Object? v) => v is int ? v : 0;

  /// 🔒 native بيبعت `onHookLatched` لحظة ما المراقب يلقط hook جديد على دالة
  /// حرجة (بدل ما ننتظر الفحص الدوري). [onLatched] = null بيشيل المستمع.
  /// أي استثناء جوّه المستمع بيتبلع (مفيش حاجة ترجع لـ native).
  static void setHookLatchedListener(void Function()? onLatched) {
    if (onLatched == null) {
      _channel.setMethodCallHandler(null);
      return;
    }
    _channel.setMethodCallHandler((MethodCall call) async {
      if (call.method == 'onHookLatched') {
        try {
          onLatched();
        } catch (_) {}
      }
      return null;
    });
  }

  /// [trustedModuleMarkers]: أجزاء أسماء DLLs شرعية تُستثنى من فحص "DLL غير
  /// موثوق" (مصدرها TamperGuard).
  static Future<NativeCheckResult?> runChecks(
      List<String> trustedModuleMarkers) async {
    try {
      final raw = await _channel
          .invokeMethod<Map<Object?, Object?>>(
              'runSecurityChecks', trustedModuleMarkers)
          .timeout(const Duration(seconds: 3));
      if (raw == null) return null;
      final count = raw['moduleCount'];
      return NativeCheckResult(
        debugger: raw['debugger'] == true,
        debuggerSignal: _str(raw['debuggerSignal']),
        frida: raw['frida'] == true,
        fridaModule: _str(raw['fridaModule']),
        untrustedName: _str(raw['untrustedName']),
        untrustedPath: _str(raw['untrustedPath']),
        moduleCount: count is int ? count : -1,
        vmSignal: _str(raw['vmSignal']),
        hookSignal: _str(raw['hookSignal']),
        hookInfo: _str(raw['hookInfo']),
        hookSignalOwners: _str(raw['hookSignalOwners']),
        hookInfoOwners: _str(raw['hookInfoOwners']),
        hookLatchedOwners: _str(raw['hookLatchedOwners']),
        hookLatched: _str(raw['hookLatched']),
        hookLatchedHits: _int(raw['hookLatchedHits']),
        hookWatchdogActive: raw['hookWatchdogActive'] == true,
        hookWatchdogBeat: _int(raw['hookWatchdogBeat']),
        execPrivate: _int(raw['execPrivate']),
        rwxPrivate: _int(raw['rwxPrivate']),
        rwxPrivateKb: _int(raw['rwxPrivateKb']),
        foreignThreadSignal: _str(raw['foreignThreadSignal']),
        foreignThreadPath: _str(raw['foreignThreadPath']),
        foreignThreadLatched: raw['foreignThreadLatched'] == true,
        handleHolders: _int(raw['handleHolders']),
        handleHoldersFirst: _str(raw['handleHoldersFirst']),
        handleHoldersInfo: _str(raw['handleHoldersInfo']),
        liveRipSignal: _str(raw['liveRipSignal']),
        liveRipPending: _str(raw['liveRipPending']),
        dllNotifyUntrustedName: _str(raw['dllNotifyUntrustedName']),
        dllNotifyUntrustedPath: _str(raw['dllNotifyUntrustedPath']),
        dllNotifyUntrustedCount: _int(raw['dllNotifyUntrustedCount']),
        dllNotifyTotalCount: _int(raw['dllNotifyTotalCount']),
        dllGroupHit: _str(raw['dllGroupHit']),
        mappedLatchedThread: _str(raw['mappedLatchedThread']),
        dllNotifyActive: raw['dllNotifyActive'] == true,
        parentProcessName: _str(raw['parentProcessName']),
        parentProcessPath: _str(raw['parentProcessPath']),
        parentProcessSuspicious: raw['parentProcessSuspicious'] == true,
        parentProcessUnknown: raw['parentProcessUnknown'] == true,
        parentProcessNotAllowed: raw['parentProcessNotAllowed'] == true,
        foreignThreadDiag: _str(raw['foreignThreadDiag']),
        buildId: _str(raw['buildId']),
        structuralActive: raw['structuralActive'] == true,
        structuralBeat: _int(raw['structuralBeat']),
        nonImageExecAllocs: _int(raw['nonImageExecAllocs']),
        nonImageExecKb: _int(raw['nonImageExecKb']),
        mappedExecAllocs: _int(raw['mappedExecAllocs']),
        mappedExecKb: _int(raw['mappedExecKb']),
        peNonImageExec: _int(raw['peNonImageExec']),
        peNonImageFirst: _str(raw['peNonImageFirst']),
        fridaThreadNames: _int(raw['fridaThreadNames']),
        fridaThreadNamesFirst: _str(raw['fridaThreadNamesFirst']),
        fridaPipes: _int(raw['fridaPipes']),
        exportHooks: _str(raw['exportHooks']),
        exportHooksCount: _int(raw['exportHooksCount']),
        exportHooksInfo: _int(raw['exportHooksInfo']),
        textMismatch: _str(raw['textMismatch']),
        textMismatchCount: _int(raw['textMismatchCount']),
        structuralDiag: _str(raw['structuralDiag']),
        structuralDetail: _str(raw['structuralDetail']),
      );
    } catch (_) {
      return null;
    }
  }

  /// 🔒 [بند 2] مسح خفيف لمناطق الذاكرة الخاصة القابلة للتنفيذ بس (بدون باقي
  /// الفحوصات)، للـ timer السريع في SecurityMonitor. null = runner قديم / timeout
  /// (fail-open: الفحص الدوري العادي لسه شغّال).
  static Future<ExecPrivateScan?> scanExecPrivate() async {
    try {
      final raw = await _channel
          .invokeMethod<Map<Object?, Object?>>('scanExecPrivate')
          .timeout(const Duration(seconds: 2));
      if (raw == null) return null;
      return ExecPrivateScan(
        execPrivate: _int(raw['execPrivate']),
        rwxPrivate: _int(raw['rwxPrivate']),
        rwxPrivateKb: _int(raw['rwxPrivateKb']),
      );
    } catch (_) {
      return null;
    }
  }

  /// 🔒 [تقوية فحص الـ hooks] بيبلّغ native هل فحص api_hook مفعّل للحجب (مش
  /// مراقبة بس). native بيستخدمها عشان ما يمنعش السر في وضع المراقبة. فشل
  /// الاتصال صامت (native الافتراضي: مراقبة).
  static Future<void> setHookEnforced(bool enforced) async {
    try {
      await _channel
          .invokeMethod<bool>('setHookEnforced', enforced)
          .timeout(const Duration(seconds: 3));
    } catch (_) {}
  }

  /// 🔒 [تطوير ١] بيبعت لـ native قايمة TamperGuard.trustedModuleMarkers
  /// الكاملة، عشان يحدّث الماركرز اللي LdrRegisterDllNotification بيستخدمها
  /// (المسجّلة بقايمة فاضية من main() قبل ما Dart يبدأ أصلًا). يتنادى مرة
  /// واحدة بس، بدري قد ما يمكن بعد أول فتحة (راجع SecurityMonitor). فشل
  /// الاتصال هنا "صامت" ومش خطير: الفحص الدوري العادي (untrusted_module)
  /// لسه شغّال بنفس القايمة في كل الأحوال.
  static Future<void> updateDllMonitorMarkers(
      List<String> trustedModuleMarkers) async {
    try {
      await _channel
          .invokeMethod<bool>(
              'updateDllMonitorMarkers', trustedModuleMarkers)
          .timeout(const Duration(seconds: 3));
    } catch (_) {}
  }

  /// 🔒 التحكم عن بُعد: جلسة Remote Desktop + الإدخال المحقون.
  /// [monitorInput] false = الـ runner بيشيل مراقبة الإدخال (الفحص مقفول من
  /// لوحة التحكم). null = مش متاح (runner قديم / timeout) → مفيش حكم (fail-open).
  static Future<RemoteControlStatus?> remoteControl({
    required bool monitorInput,
    required int windowMs,
  }) async {
    try {
      final raw = await _channel
          .invokeMethod<Map<Object?, Object?>>(
              'getRemoteControlStatus', <String, Object>{
            'monitorInput': monitorInput,
            'windowMs': windowMs,
          })
          .timeout(const Duration(seconds: 3));
      if (raw == null) return null;
      return RemoteControlStatus(
        remoteSession: raw['remoteSession'] == true,
        sessionProtocol: _str(raw['sessionProtocol']),
        inputMonitorActive: raw['inputMonitorActive'] == true,
        injectedRecent: _int(raw['injectedRecent']),
        injectedTotal: _int(raw['injectedTotal']),
      );
    } catch (_) {
      return null;
    }
  }

  /// 🔒 عدد الشاشات النشطة (HDMI / بروجكتر / Duplicate...). null = مش متاح
  /// (runner قديم / timeout) → مفيش حكم (fail-open).
  static Future<DisplayConfigStatus?> displayStatus() async {
    try {
      final raw = await _channel
          .invokeMethod<Map<Object?, Object?>>('getDisplayStatus')
          .timeout(const Duration(seconds: 3));
      if (raw == null) return null;
      return DisplayConfigStatus(
        ok: raw['ok'] == true,
        activeCount: _int(raw['activeCount']),
        cloned: raw['cloned'] == true,
        types: _str(raw['types']),
        internalOff: raw['internalOff'] == true,
      );
    } catch (_) {
      return null;
    }
  }

  /// 🔒 [المرحلة 2 - ٦] إعادة فحص سلامة الملفات (خفيفة). null = مش متاح
  /// (runner قديم / timeout) والمستدعي بيعتبرها "مفيش حكم" (fail-open).
  static Future<IntegrityRecheck?> recheckIntegrity() async {
    try {
      final raw = await _channel
          .invokeMethod<Map<Object?, Object?>>('recheckIntegrity')
          .timeout(const Duration(seconds: 5));
      if (raw == null) return null;
      return IntegrityRecheck(
        status: _str(raw['status']),
        reason: _str(raw['reason']),
        detail: _str(raw['detail']),
        enforced: raw['enforced'] == true,
      );
    } catch (_) {
      return null;
    }
  }

  /// اسم جهاز إخراج الصوت الافتراضي. null = مش متاح (fail-open).
  static Future<String?> defaultAudioOutput() async {
    try {
      final v = await _channel
          .invokeMethod<String>('getDefaultAudioOutput')
          .timeout(const Duration(seconds: 3));
      return (v == null || v.isEmpty) ? null : v;
    } catch (_) {
      return null;
    }
  }

  /// الـ Default Format الحقيقي لجهاز الصوت الافتراضي. null = مش متاح/فشلت
  /// القراءة (المتصل لازم يرجع للبروفايلات الثابتة — fail-open).
  static Future<DeviceAudioFormat?> defaultAudioFormat() async {
    try {
      final raw = await _channel
          .invokeMethod<Map<Object?, Object?>>('getDefaultAudioFormat')
          .timeout(const Duration(seconds: 3));
      if (raw == null) return null;
      int? n(Object? v) => v is int ? v : null;
      final ch = n(raw['channels']);
      final rate = n(raw['sampleRate']);
      final bits = n(raw['bits']);
      if (ch == null || rate == null || bits == null) return null;
      if (ch < 1 || rate < 8000 || bits < 8) return null;
      return DeviceAudioFormat(
        channels: ch,
        sampleRate: rate,
        bits: bits,
        validBits: n(raw['validBits']) ?? bits,
        isFloat: raw['isFloat'] == true,
      );
    } catch (_) {
      return null;
    }
  }

  /// بصمة العتاد (بتتحسب في native كل مرة). 🔒 مفيش كاش في Dart: القيمتين
  /// الأولانيين هما نفس مادة معرّف الجهاز، فتخزينهم هنا كان هيسرّبه. بتتنادى
  /// مرة واحدة عند تسجيل الدخول بس (collectInfo)، فمفيش تكلفة تُذكر.
  static Future<HardwareFingerprint?> hardwareFingerprint() async {
    try {
      final raw = await _channel
          .invokeMethod<Map<Object?, Object?>>('getHardwareFingerprint')
          .timeout(const Duration(seconds: 5));
      if (raw == null) return null;
      String? nz(Object? v) => (v is String && v.isNotEmpty) ? v : null;
      final fp = HardwareFingerprint(
        machineGuid: nz(raw['machineGuid']),
        smbiosUuid: nz(raw['smbiosUuid']),
        diskSerial: nz(raw['diskSerial']),
        composite: nz(raw['composite']),
      );
      return fp;
    } catch (_) {
      return null;
    }
  }

  /// 🔒 بيخلّي native يحسب معرّف الجهاز من العتاد (مرة واحدة) ويخزّنه مشفّر.
  /// مابيرجّعش المعرّف. null = القناة مش متاحة / timeout.
  static Future<DeviceIdStatus?> ensureDeviceId() async {
    try {
      final raw = await _channel
          .invokeMethod<Map<Object?, Object?>>('ensureDeviceId')
          .timeout(const Duration(seconds: 5));
      if (raw == null) return null;
      return DeviceIdStatus(
        active: raw['active'] == true,
        source: _str(raw['source']),
      );
    } catch (_) {
      return null;
    }
  }

  /// 🔒 آخر حل ثابت: native بيولّد معرّف مرة واحدة، يشفّره (DPAPI) ويحفظه في
  /// HKCU، وبيقراه في كل تشغيل بعد كده. true = فيه معرّف متخزّن بعد النداء.
  static Future<bool> ensurePersistedDeviceId() async {
    try {
      final ok = await _channel
          .invokeMethod<bool>('ensurePersistedId')
          .timeout(const Duration(seconds: 5));
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  /// 🔒 المعرّف (فكّ تشفير لحظي في native). null = مفيش معرّف متخزّن / فشل.
  /// المستدعي مايحتفظش بالقيمة في متغيّر طويل العمر.
  static Future<String?> deviceId() async {
    try {
      final v = await _channel
          .invokeMethod<String>('getDeviceId')
          .timeout(const Duration(seconds: 3));
      return (v == null || v.isEmpty) ? null : v;
    } catch (_) {
      return null;
    }
  }

  /// 🔒 بيخزّن معرّف احتياطي (حسبته Dart: legacy / عشوائي) مشفّر في native.
  /// true = فيه معرّف متخزّن في native بعد النداء.
  static Future<bool> setFallbackDeviceId(String id, String source) async {
    try {
      final ok = await _channel
          .invokeMethod<bool>(
              'setFallbackId', <String, String>{'id': id, 'source': source})
          .timeout(const Duration(seconds: 3));
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  /// مثال: `dll=ok img=ok ext=off dacl=off`. null لو مش متاح.
  static Future<String?> hardeningStatus() async {
    try {
      final v = await _channel
          .invokeMethod<String>('getHardeningStatus')
          .timeout(const Duration(seconds: 3));
      return (v == null || v.isEmpty) ? null : v;
    } catch (_) {
      return null;
    }
  }
}
