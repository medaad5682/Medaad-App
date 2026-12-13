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

  static Future<bool> isDetected() async {
    try {
      if (_checkSmbios()) return true;
    } catch (_) {
      // فشل قراءة الـ registry لأي سبب: fail-open، نكمل من غير حظر.
    }
    try {
      if (await _checkMacAddresses()) return true;
    } catch (_) {}
    return false;
  }

  static bool _checkSmbios() {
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

    bool containsAny(String? v) =>
        v != null && _vendorMarkers.any(v.contains);

    if (containsAny(manufacturer) ||
        containsAny(product) ||
        containsAny(family)) {
      return true;
    }

    if ((manufacturer?.contains(_hyperVManufacturer) ?? false) &&
        (product?.contains(_hyperVProduct) ?? false)) {
      return true;
    }

    return false;
  }

  /// بنستخدم أداة `getmac` المدمجة في ويندوز (بدل قراءة بنية
  /// IP_ADAPTER_ADDRESSES المعقدة عبر FFI يدوي — خطر أعلى بكتير بلا اختبار
  /// فعلي). الأداة موجودة في أي Windows بدون صلاحيات خاصة.
  static Future<bool> _checkMacAddresses() async {
    try {
      final result = await Process.run('getmac', ['/fo', 'csv', '/nh'])
          .timeout(const Duration(seconds: 3));
      if (result.exitCode != 0) return false;
      final output = (result.stdout as String).toUpperCase();
      for (final prefix in _macOuiPrefixes) {
        if (output.contains(prefix)) return true;
      }
      return false;
    } catch (_) {
      return false;
    }
  }
}
