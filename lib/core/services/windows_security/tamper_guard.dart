// 🪟 كشف الـ debugger وأدوات الحقن الديناميكي (Frida وما شابهها).
library;

import 'dart:io';

import 'win32_bindings.dart';

class TamperGuard {
  TamperGuard._();

  static const _fridaModuleMarkers = <String>[
    'frida-agent',
    'frida-gadget',
    'frida-helper',
  ];

  /// IsDebuggerPresent + CheckRemoteDebuggerPresent معًا.
  static bool isDebuggerAttached() => Win32Bindings.isDebuggerAttached();

  /// طبقتان معًا:
  ///  1) فحص موديولات عمليتنا نفسها (frida-agent.dll / frida-gadget.dll) —
  ///     الإشارة الأدق على Windows تحديدًا (Frida على ويندوز بيشتغل غالبًا
  ///     بحقن DLL في العملية، مش عن طريق daemon خارجي زي أندرويد/iOS).
  ///  2) منفذ 27042 الافتراضي — إشارة إضافية لو frida-server شغّال بوضع TCP.
  static Future<bool> isFridaDetected() async {
    try {
      if (Win32Bindings.listOwnProcessModuleNames().any(
          (n) => _fridaModuleMarkers.any(n.toLowerCase().contains))) {
        return true;
      }
    } catch (_) {}

    Socket? socket;
    try {
      socket = await Socket.connect('127.0.0.1', 27042,
          timeout: const Duration(milliseconds: 300));
      return true;
    } catch (_) {
      return false;
    } finally {
      socket?.destroy();
    }
  }
}
