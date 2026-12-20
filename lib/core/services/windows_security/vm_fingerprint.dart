// 🪟 كشف البيئة الافتراضية: بنعتمد بس على بصمات مزوّد VM محددة (أسماء/قيم
// SMBIOS معروفة، أو MAC بادئته معروفة)، ومش بنعتمد خالص على "hypervisor bit"
// العام، لأن ده بيتفعّل كمان مع Core Isolation / Memory Integrity / WSL2 على
// جهاز حقيقي عادي تمامًا — واعتماده كان هيحجب طلاب أبرياء غلط.
library;

import 'dart:io';

import 'win32_bindings.dart';

class VmFingerprint {
  VmFingerprint._();

  static const _bioKey = r'HARDWARE\DESCRIPTION\System\BIOS';

  // أسماء مزوّدي VM معروفة. ظهور أي واحدة منها في SystemManufacturer أو
  // SystemProductName أو SystemFamily كافٍ لاعتبارها VM.
  static const _vendorMarkers = <String>[
    'vmware',
    'innotek gmbh', // VirtualBox
    'virtualbox',
    'qemu',
    'xen',
    'parallels',
  ];

  // Hyper-V (كـ VM ضيف فعلي، مش كمنصة مفعّلة للمضيف بسبب WSL2/Docker):
  // الشركة المصنّعة "Microsoft Corporation" وحدها مش كافية — أجهزة Surface
  // الحقيقية بتحمل نفس القيمة. لازم اسم المنتج يكون "Virtual Machine" تحديدًا
  // كمان في نفس الوقت.
  static const _hyperVManufacturer = 'microsoft corporation';
  static const _hyperVProduct = 'virtual machine';

  // بادئات MAC (OUI) مخصصة رسميًا لمزوّدي VM — ظهورها على أي كارت شبكة في
  // الجهاز (حتى لو كارت تاني فعلي موجود بجانبه) إشارة قوية وموثوقة.
  static const _macOuiPrefixes = <String>[
    '08-00-27', '0A-00-27', // VirtualBox
    '00-05-69', '00-0C-29', '00-1C-14', '00-50-56', // VMware
    '00-15-5D', // Hyper-V (ضيف)
    '52-54-00', // QEMU/KVM
  ];

  static Future<bool> isDetected() async => (await detectedSignal()) != null;

  /// 🔒 [المرحلة 1 - بند 4] نفس الفحص لكن بيرجّع الإشارة اللي اتطابقت
  /// (`smbios:<marker>` أو `mac`) عشان تتبعت في تقارير الأمان. null = مفيش VM.
  static Future<String?> detectedSignal() async {
    try {
      final smbios = _checkSmbios();
      if (smbios != null) return smbios;
    } catch (_) {
      // فشل قراءة الـ registry لأي سبب: fail-open، نكمل من غير حظر.
    }
    try {
      if (await _checkMacAddresses()) return 'mac';
    } catch (_) {}
    return null;
  }

  static String? _checkSmbios() {
    final manufacturer =
        Win32Bindings.readRegistryString(
                Win32Bindings.hkeyLocalMachine, _bioKey, 'SystemManufacturer')
            ?.toLowerCase();
    final product =
        Win32Bindings.readRegistryString(
                Win32Bindings.hkeyLocalMachine, _bioKey, 'SystemProductName')
            ?.toLowerCase();
    final family =
        Win32Bindings.readRegistryString(
                Win32Bindings.hkeyLocalMachine, _bioKey, 'SystemFamily')
            ?.toLowerCase();

    String? firstMarker(String? v) {
      if (v == null) return null;
      for (final m in _vendorMarkers) {
        if (v.contains(m)) return m;
      }
      return null;
    }

    final marker =
        firstMarker(manufacturer) ?? firstMarker(product) ?? firstMarker(family);
    if (marker != null) return 'smbios:$marker';

    if ((manufacturer?.contains(_hyperVManufacturer) ?? false) &&
        (product?.contains(_hyperVProduct) ?? false)) {
      return 'smbios:hyperv';
    }

    return null;
  }

  /// 🔒 [الجزء 1] نتيجة فحص الـ MAC بتتخزّن بعد أول تشغيل ناجح: عناوين الـ MAC
  /// مش بتتغير أثناء تشغيل التطبيق، فمفيش داعي نفتح عملية `getmac` جديدة كل
  /// 5 ثواني (كانت بتستهلك موارد وبتدي فرصة لأي أداة تراقب/تعطّل العملية).
  static bool? _macCheckCache;

  /// بنستخدم أداة `getmac` المدمجة في ويندوز (بدل قراءة بنية
  /// IP_ADAPTER_ADDRESSES المعقدة عبر FFI يدوي — خطر أعلى بكتير بلا اختبار
  /// فعلي). الأداة موجودة في أي Windows بدون صلاحيات خاصة.
  ///
  /// 🔒 [الجزء 1] بنشغّلها بالمسار الكامل `%SystemRoot%\System32\getmac.exe`
  /// بدل الاسم المجرد؛ لأن ويندوز بيدوّر على الاسم المجرد في مجلد التطبيق
  /// الأول، فأي حد يحط `getmac.exe` مزيّف جنب الـ exe كان يقدر يعطّل الفحص.
  static Future<bool> _checkMacAddresses() async {
    final cached = _macCheckCache;
    if (cached != null) return cached;
    try {
      final root = Platform.environment['SystemRoot'] ??
          Platform.environment['windir'] ??
          r'C:\Windows';
      final exe = '$root\\System32\\getmac.exe';
      final result = await Process.run(exe, ['/fo', 'csv', '/nh'])
          .timeout(const Duration(seconds: 3));
      if (result.exitCode != 0) return false; // مش بنخزّن الفشل: نحاول تاني
      final output = (result.stdout as String).toUpperCase();
      var found = false;
      for (final prefix in _macOuiPrefixes) {
        if (output.contains(prefix)) {
          found = true;
          break;
        }
      }
      _macCheckCache = found;
      return found;
    } catch (_) {
      return false;
    }
  }
}
