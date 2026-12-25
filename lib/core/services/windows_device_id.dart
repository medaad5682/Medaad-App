
import 'package:device_info_plus/device_info_plus.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'windows_security/native_security.dart';
import 'windows_security/security_config.dart';
import 'windows_security/security_log.dart';
import 'windows_security/win32_bindings.dart';

/// معرّف الجهاز لنسخة Windows (القيمة اللي بتتبعت مع تسجيل الدخول وبتتربط
/// بالحساب على السيرفر — لازم تفضل ثابتة لنفس الجهاز).
///
/// 🔒 المعرّف **مش بيتخزّن على الجهاز خالص** (لا Hive ولا ملف)، و**مش بيتخزّن
/// في Dart كمان**. بيتحسب من العتاد جوّه الـ runner (C++) مرة واحدة في الجلسة
/// وبيتحفظ هناك **مشفّر في الذاكرة** (device_id_store.cpp: CryptProtectMemory،
/// واحتياطيًا XOR بمفتاح عشوائي). Dart بيطلبه من native وقت الحاجة بس
/// (`getRequestHeaders` مع كل طلب، أو [resolve] وقت تسجيل الدخول) ومابيحتفظش
/// بنسخة طويلة العمر:
///   • `win_v2_<16 hex MachineGuid><16 hex SMBIOS UUID>` — الحالة العادية
///     (SHA-256 مملّح لكل عنصر؛ مفيش قيم خام).
///   • `win_v2g_<16 hex MachineGuid>` — لو الـ SMBIOS UUID مش متاح/placeholder.
/// لو قراءة العتاد فشلت: المسار القديم `win_<WindowsDeviceInfo.deviceId>`
/// (بيتحسب في Dart مرة واحدة وبيتبعت لـ native `setFallbackId` عشان يتخزّن
/// مشفّر زيّ الباقي). ولو ده كمان فشل: `win_p_<32 hex>` معرّف عشوائي بيتولّد
/// **مرة واحدة** في native، مشفّر بـ DPAPI ومحفوظ في HKCU، وبيتقرا في كل
/// تشغيل بعد كده.
///
/// 🔒 **مفيش أي معرّف عشوائي لكل تشغيل**: المعرّف لازم يفضل ثابت لنفس الحساب
/// على نفس الجهاز، وإلا كل فتحة للتطبيق هتتعامل كجهاز جديد. لو مفيش ولا
/// مصدر ثابت متاح، [resolve]/[ensure] بيرموا [DeviceIdUnavailableException]
/// (مفيش تخمين).
///
/// ⚠️ حدّ لازم تعرفه: المعرّف بيتبعت للسيرفر مع كل طلب، فأي حد يقدر يعمل hook
/// جوّه العملية (على الـ MethodChannel أو الـ interceptor أو دالة فك التشفير
/// في native) يقدر يشوفه. التشفير بيقلّل نافذة ظهوره في الذاكرة (memory dump /
/// سكان للـ heap)، مش بيمنع الـ hooking. التخزين على القرص بيتشال عشان نسخ
/// ملفات التطبيق ما يكفيش.
/// اتّرمت لما مفيش مصدر ثابت لمعرّف الجهاز (لا عتاد ولا registry ولا تخزين
/// DPAPI). مابنستخدمش معرّف عشوائي بدالها.
class DeviceIdUnavailableException implements Exception {
  const DeviceIdUnavailableException();

  @override
  String toString() => 'DeviceIdUnavailableException: no stable device id source';
}

class WindowsDeviceId {
  WindowsDeviceId._();

  static const String prefix = 'win_';

  static Future<void>? _ensuring;

  /// ⚠️ مسار طوارئ فقط: لو قناة native نفسها مش متاحة (مش المفروض يحصل على
  /// runner سليم) والمعرّف الثابت (legacy من registry) اتحسب في Dart. في
  /// الحالة العادية دي دايمًا null.
  static String? _degraded;

  /// المعرّف الحالي لو اتفعّل في الجلسة دي (من native)، وإلا null.
  /// (كانت `current` sync؛ بقت async لأن القيمة مابقتش في Dart.)
  static Future<String?> peek() async {
    final d = _degraded;
    if (d != null) return d;
    return NativeSecurity.deviceId();
  }

  /// بيتأكد إن المعرّف اتحسب واتخزّن (مشفّر) في native، **من غير ما يرجّعه**.
  /// مرة واحدة في الجلسة. بعدها `PlatformHeaders.fresh(withDeviceId: true)`
  /// بيجيب المعرّف مع الهيدرز.
  /// بيرمي [DeviceIdUnavailableException] لو مفيش مصدر ثابت (ومابيكاشيش الفشل،
  /// فالنداء الجاي بيحاول من جديد).
  static Future<void> ensure() async {
    if (_degraded != null) return;
    try {
      await (_ensuring ??= _ensure());
    } catch (_) {
      _ensuring = null;
      rethrow;
    }
  }

  /// بيرجّع المعرّف (فك تشفير لحظي من native). للاستخدام العابر فقط (جسم طلب
  /// تسجيل الدخول مثلًا) — **ماتحتفظش بالنتيجة** في field طويل العمر.
  static Future<String> resolve() async {
    await ensure();
    final d = _degraded;
    if (d != null) return d;
    final id = await NativeSecurity.deviceId();
    if (id != null && id.isNotEmpty) return id;
    throw const DeviceIdUnavailableException();
  }

  static Future<void> _ensure() async {
    // 1) من العتاد داخل native (الحالة العادية).
    final st = await NativeSecurity.ensureDeviceId();
    if (st != null && st.active) {
      SecurityLog.write(
          'device_id', 'source=${st.source} (native, encrypted in memory)');
      return;
    }

    // 2) المسار القديم من الـ registry (ثابت لنفس الجهاز). بيتحسب في Dart مرة
    //    واحدة وبيتبعت لـ native عشان يتخزّن مشفّر.
    String? legacy;
    try {
      final info = await DeviceInfoPlugin().windowsInfo;
      final raw = info.deviceId.replaceAll(RegExp(r'[{}\s]'), '');
      if (raw.isNotEmpty) legacy = '$prefix$raw';
    } catch (_) {
      // نكمل للمسار التالي
    }
    if (legacy != null) {
      final stored =
          st != null && await NativeSecurity.setFallbackDeviceId(legacy, 'legacy-registry');
      if (!stored) _degraded = legacy; // native مش متاح — المعرّف برضو ثابت
      SecurityLog.write('device_id',
          'source=legacy-registry len=${legacy.length} (${stored ? 'native, encrypted' : 'dart, degraded'})');
      return;
    }

    // 3) آخر حل ثابت: معرّف بيتولّد مرة واحدة ويتحفظ مشفّر (DPAPI) في HKCU.
    if (st != null && await NativeSecurity.ensurePersistedDeviceId()) {
      SecurityLog.write(
          'device_id', 'source=persisted-dpapi (native, encrypted in memory)');
      return;
    }

    // مفيش مصدر ثابت: مابنخترعش معرّف عشوائي (هيتغيّر كل تشغيل).
    SecurityLog.write('device_id', 'source=none (no stable source)');
    throw const DeviceIdUnavailableException();
  }

  /// بيرجّع المعرّف (من native) ومش بيخزّنه. الاسم قديم عشان شاشة الدخول
  /// تفضل زي ما هي. بيمسح أي معرّف كان متخزّن من نسخ قديمة.
  static Future<String> getAndSave(Box box) async {
    final id = await resolve();
    try {
      if (box.containsKey('device_id')) await box.delete('device_id');
    } catch (_) {}
    return id;
  }

  /// 🪟 تفاصيل جهاز الويندوز اللي بتتبعت مع تسجيل الدخول وبتظهر للسوبر أدمن
  /// في صفحة إدارة الطلاب (devices.windows_device_info).
  /// بنبعت بيانات تقنية فقط (بدون اسم المستخدم أو المالك أو مفتاح المنتج).
  /// أي فشل في القراءة يرجّع null => تسجيل الدخول يكمل عادي بدون التفاصيل.
  static Future<Map<String, dynamic>?> collectInfo() async {
    try {
      final w = await DeviceInfoPlugin().windowsInfo;
      final out = <String, dynamic>{
        'platform': 'windows',
        'computer_name': w.computerName,
        'product_name': w.productName,
        'display_version': w.displayVersion,
        'edition_id': w.editionId,
        'os_version': '${w.majorVersion}.${w.minorVersion}.${w.buildNumber}',
        'build_number': w.buildNumber,
        'build_lab': w.buildLab,
        'cores': w.numberOfCores,
        'ram_mb': w.systemMemoryInMegabytes,
      };
      // 🎮 كارت/كروت الشاشة (الاسم + إصدار التعريف + حجم الذاكرة لو متاح)
      final gpus = _collectGpus();
      if (gpus.isNotEmpty) out['gpus'] = gpus;
      // 🔒 [المرحلة 2 - بند 10] بصمة عتاد مركّبة (MachineGuid + SMBIOS UUID +
      // رقم قرص) كـ SHA-256 مملّح لكل عنصر + composite. مفيش قيم خام. معرّف
      // الجهاز الحالي (`win_...`) ما اتغيّرش خالص — دي بيانات إضافية بس، عشان
      // السيرفر يبدأ يجمّعها ويقارن (مثلاً "2 من 3 عناصر متطابقين") قبل أي
      // ترحيل. لو السيرفر بيرفض مفتاح غير معروف في deviceInfo، اقفلها من
      // لوحة التحكم (device_fingerprint).
      await SecurityConfig.instance.ready;
      if (SecurityConfig.instance.enabled('device_fingerprint')) {
        try {
          final fp = await NativeSecurity.hardwareFingerprint();
          if (fp != null && fp.composite != null) out['device_fp'] = fp.toJson();
        } catch (_) {}
      }
      try {
        final pkg = await PackageInfo.fromPlatform();
        out['app_version'] = pkg.version;
        out['app_build'] = pkg.buildNumber;
      } catch (_) {}
      out.removeWhere((_, v) => v == null || (v is String && v.trim().isEmpty));
      return out;
    } catch (_) {
      return null;
    }
  }

  static const _gpuClassKey =
      r'SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}';

  /// 🎮 قراءة كروت الشاشة من الـ registry (فئة Display adapters): كل adapter
  /// بيتسجل في مفتاح فرعي 0000، 0001، ... بـ DriverDesc و DriverVersion
  /// وحجم الذاكرة في HardwareInformation.qwMemorySize.
  /// بدون Process.run/PowerShell عشان ما نبطّئش تسجيل الدخول ولا نثير تنبيهات الأمان.
  /// أي فشل => قائمة فاضية والدخول يكمل عادي.
  static List<Map<String, dynamic>> _collectGpus() {
    final gpus = <Map<String, dynamic>>[];
    try {
      final seen = <String>{};
      for (var i = 0; i < 12; i++) {
        final sub = '$_gpuClassKey\\${i.toString().padLeft(4, '0')}';
        final name = Win32Bindings.readRegistryString(
                Win32Bindings.hkeyLocalMachine, sub, 'DriverDesc')
            ?.trim();
        if (name == null || name.isEmpty) continue;

        final driver = Win32Bindings.readRegistryString(
                Win32Bindings.hkeyLocalMachine, sub, 'DriverVersion')
            ?.trim();
        final provider = Win32Bindings.readRegistryString(
                Win32Bindings.hkeyLocalMachine, sub, 'ProviderName')
            ?.trim();
        final vramBytes = Win32Bindings.readRegistryInt(
            Win32Bindings.hkeyLocalMachine,
            sub,
            'HardwareInformation.qwMemorySize');

        // نتجنب تكرار نفس الكارت لو اتسجل في أكتر من مفتاح
        final key = '$name|${driver ?? ''}';
        if (!seen.add(key)) continue;

        final gpu = <String, dynamic>{'name': name};
        if (driver != null && driver.isNotEmpty) gpu['driver_version'] = driver;
        if (provider != null && provider.isNotEmpty) gpu['provider'] = provider;
        if (vramBytes != null && vramBytes > 0) {
          gpu['vram_mb'] = vramBytes ~/ (1024 * 1024);
        }
        gpus.add(gpu);
      }
    } catch (_) {}
    return gpus;
  }
}
