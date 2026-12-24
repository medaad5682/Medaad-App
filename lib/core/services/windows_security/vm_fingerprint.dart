// 🪟 كشف البيئة الافتراضية: بنعتمد بس على بصمات مزوّد VM محددة (أسماء/قيم
// SMBIOS معروفة)، ومش بنعتمد خالص على "hypervisor bit"
// العام، لأن ده بيتفعّل كمان مع Core Isolation / Memory Integrity / WSL2 على
// جهاز حقيقي عادي تمامًا — واعتماده كان هيحجب طلاب أبرياء غلط.
library;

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

  static Future<bool> isDetected() async => (await detectedSignal()) != null;

  /// 🔒 [المرحلة 1 - بند 4] نفس الفحص لكن بيرجّع الإشارة اللي اتطابقت
  /// (`smbios:<marker>`) عشان تتبعت في تقارير الأمان. null = مفيش VM.
  static Future<String?> detectedSignal() async {
    try {
      final smbios = _checkSmbios();
      if (smbios != null) return smbios;
    } catch (_) {
      // فشل قراءة الـ registry لأي سبب: fail-open، نكمل من غير حظر.
    }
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
}
