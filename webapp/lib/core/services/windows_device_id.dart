import 'dart:math';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'windows_security/native_security.dart';
import 'windows_security/security_log.dart';
import 'windows_security/security_policy.dart';
import 'windows_security/win32_bindings.dart';

/// معرّف الجهاز لنسخة Windows (القيمة اللي بتتبعت مع تسجيل الدخول وبتتربط
/// بالحساب على السيرفر — لازم تفضل ثابتة لنفس الجهاز).
///
/// 🔒 [المرحلة 2 - بند 10] الإصدار 2: المعرّف بقى مشتق من العتاد عن طريق الـ
/// runner (C++)، مش من قيمة registry واحدة:
///   • `win_v2_<16 hex MachineGuid><16 hex SMBIOS UUID>` — الحالة العادية.
///     (SHA-256 مملّح لكل عنصر؛ مفيش قيم خام.) لازم الاتنين يتطابقوا، فنسخ
///     الـ registry وحدها أو استنساخ صورة ويندوز على جهاز تاني بيطلّع معرّف مختلف.
///   • `win_v2g_<16 hex MachineGuid>` — لو الـ SMBIOS UUID مش متاح/placeholder.
/// ترتيب الاختيار:
///   1) العتاد (يُعاد حسابه في كل مرة — القيمة المخزّنة مش بنثق فيها عشان نسخ
///      ملفات التطبيق لجهاز تاني ما ينقلش الهوية).
///   2) لو قراءة العتاد فشلت: المعرّف v2 المخزّن (لو موجود) عشان ما يتغيّرش.
///   3) المسار القديم `win_<WindowsDeviceInfo.deviceId>`.
///   4) معرّف احتياطي عشوائي يتخزّن.
class WindowsDeviceId {
  WindowsDeviceId._();

  static const String prefix = 'win_';
  static const String _v2 = 'win_v2';

  /// المعرّف المشتق من العتاد، أو null لو الـ runner/القراءة مش متاحين.
  static Future<String?> _fromHardware() async {
    try {
      final fp = await NativeSecurity.hardwareFingerprint();
      final g = fp?.machineGuid;
      if (g == null || g.length < 16) return null;
      final u = fp?.smbiosUuid;
      if (u != null && u.length >= 16) {
        return '${_v2}_${g.substring(0, 16)}${u.substring(0, 16)}';
      }
      return '${_v2}g_${g.substring(0, 16)}';
    } catch (_) {
      return null;
    }
  }

  static Future<String> getAndSave(Box box) async {
    String? id = await _fromHardware();
    var source = 'hardware';

    if (id == null) {
      final stored = box.get('device_id');
      if (stored is String && stored.startsWith(_v2)) {
        id = stored;
        source = 'stored-v2';
      }
    }

    if (id == null) {
      try {
        final info = await DeviceInfoPlugin().windowsInfo;
        final raw = info.deviceId.replaceAll(RegExp(r'[{}\s]'), '');
        if (raw.isNotEmpty) {
          id = '$prefix$raw';
          source = 'legacy-registry';
        }
      } catch (_) {
        // نكمل بالمسار الاحتياطي أدناه
      }
    }

    if (id == null) {
      final stored = box.get('device_id');
      if (stored is String && stored.startsWith(prefix)) {
        id = stored;
        source = 'stored';
      } else {
        id =
            '${prefix}fallback_${DateTime.now().millisecondsSinceEpoch}_${Random().nextInt(100000)}';
        source = 'random-fallback';
      }
    }

    SecurityLog.write('device_id', 'source=$source len=${id.length}');
    await box.put('device_id', id);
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
      // SecurityPolicy.sendDeviceFingerprint.
      if (SecurityPolicy.sendDeviceFingerprint) {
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
