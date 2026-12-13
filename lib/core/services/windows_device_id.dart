import 'dart:math';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:hive_flutter/hive_flutter.dart';

/// معرّف الجهاز لنسخة Windows.
///
/// المصدر الأساسي: `WindowsDeviceInfo.deviceId` (ثابت حتى إعادة تثبيت Windows)
/// بالبادئة `win_`. لو تعذّر قراءته لأي سبب نُعيد استخدام المعرّف المخزّن إن كان
/// يبدأ بـ `win_`، وإلا نولّد معرّفاً احتياطياً ونخزّنه ليبقى ثابتاً.
class WindowsDeviceId {
  WindowsDeviceId._();

  static const String prefix = 'win_';

  static Future<String> getAndSave(Box box) async {
    String? id;
    try {
      final info = await DeviceInfoPlugin().windowsInfo;
      final raw = info.deviceId.replaceAll(RegExp(r'[{}\s]'), '');
      if (raw.isNotEmpty) id = '$prefix$raw';
    } catch (_) {
      // نكمل بالمسار الاحتياطي أدناه
    }

    if (id == null) {
      final stored = box.get('device_id');
      if (stored is String && stored.startsWith(prefix)) {
        id = stored;
      } else {
        id =
            '${prefix}fallback_${DateTime.now().millisecondsSinceEpoch}_${Random().nextInt(100000)}';
      }
    }

    await box.put('device_id', id);
    return id;
  }
}
