// 🔒 [المرحلة 2] واجهة Dart لفحوصات الأمان native اللي في الـ runner (C++):
//  • runSecurityChecks    — debugger + الموديولات (DLL غريب / Frida) + VM (CPUID/GPU)
//  • getHardwareFingerprint — بصمة عتاد (SHA-256 مملّح، مفيش قيم خام)
//  • getHardeningStatus   — ملخّص إعدادات تحصين العملية اللي اتطبّقت
//
// كل الدوال بترجّع null عند أي فشل (runner قديم من غير الـ method، أو timeout)،
// والمستدعي بيرجع لفحوصات Dart القديمة (fail-open) بدل ما يوقف حاجة.
library;

import 'dart:async';

import 'package:flutter/services.dart';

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
    this.execPrivate = 0,
    this.rwxPrivate = 0,
    this.rwxPrivateKb = 0,
  });

  final bool debugger;
  final String debuggerSignal;
  final bool frida;
  final String fridaModule;
  final String untrustedName;
  final String untrustedPath;
  final int moduleCount;
  final String vmSignal;

  /// 🔒 [المرحلة 2 - ٢] "patch:<func>" / "eat:<func>" أو فاضي.
  final String hookSignal;

  /// 🔒 [المرحلة 2 - ٣] مناطق الذاكرة الخاصة القابلة للتنفيذ (الكل / RWX / حجم RWX).
  final int execPrivate;
  final int rwxPrivate;
  final int rwxPrivateKb;

  @override
  String toString() =>
      'debugger=$debugger(${debuggerSignal.isEmpty ? '-' : debuggerSignal}) '
      'frida=$frida(${fridaModule.isEmpty ? '-' : fridaModule}) '
      'untrusted=${untrustedName.isEmpty ? '-' : '$untrustedName @ $untrustedPath'} '
      'modules=$moduleCount vm=${vmSignal.isEmpty ? '-' : vmSignal} '
      'hook=${hookSignal.isEmpty ? '-' : hookSignal} '
      'xmem=$execPrivate/rwx=$rwxPrivate(${rwxPrivateKb}KB)';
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

class NativeSecurity {
  NativeSecurity._();

  static const MethodChannel _channel =
      MethodChannel('medaad/windows_security');

  static String _str(Object? v) => v is String ? v : '';
  static int _int(Object? v) => v is int ? v : 0;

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
        execPrivate: _int(raw['execPrivate']),
        rwxPrivate: _int(raw['rwxPrivate']),
        rwxPrivateKb: _int(raw['rwxPrivateKb']),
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

  static HardwareFingerprint? _cachedFingerprint;

  /// بصمة العتاد بتتحسب مرة واحدة في الجلسة (العتاد ما بيتغيّرش أثناء التشغيل).
  static Future<HardwareFingerprint?> hardwareFingerprint() async {
    final cached = _cachedFingerprint;
    if (cached != null) return cached;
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
      return _cachedFingerprint = fp;
    } catch (_) {
      return null;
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
