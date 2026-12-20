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

  // 🔒 [الجزء 2] أسماء ملفات exe لأدوات تحليل/تعديل/اعتراض شائعة ومجانية.
  // مطابقة بـ "contains" (مش يساوي بالظبط) عشان تغطي أرقام إصدارات مختلفة
  // (مثلاً cheatengine-x86_64.exe). إعادة تسمية الملف بتتخطى الفحص ده —
  // لمقاومة إعادة التسمية راجع [_knownToolWindowTitleMarkers] تحت، اللي
  // بيعتمد على عنوان النافذة الافتراضي بدل اسم الملف.
  //
  // ⚠️ قرار متعمَّد: ماحطيناش "Process Hacker" / "System Informer" ولا
  // "procmon" هنا رغم إنها بتتستخدم فعلًا لفحص/قتل عمليات — لأنها أدوات
  // أدمن شرعية بيستخدمها طلاب بيشتغلوا في IT أو شبكات لأسباب تانية تمامًا،
  // وحظرهم كان هيدي false positives كتير. لو شايف إنك عايز تضيفهم، الكلفة
  // (false positive لطالب بريء) أعلى من غيرهم في القايمة دي، ففكّر كويس.
  static const _knownToolProcessMarkers = <String>[
    'x32dbg', 'x64dbg', // x64dbg
    'ollydbg', // OllyDbg
    'ida64', 'idaq64', 'idaq', 'idag64', 'idag', // IDA (مجاني ومدفوع)
    'cheatengine', // Cheat Engine
    'fiddler', // Fiddler Classic / Everywhere
    'mitmproxy', 'mitmdump', 'mitmweb', // mitmproxy
    'wireshark', 'dumpcap', // Wireshark
    'dnspy', // dnSpy
    'httpdebuggerui', // HTTP Debugger
    'charles', // Charles Proxy
    'scylla', // ScyllaHide loader
    'wpe pro', 'wpespy', // WPE PRO
  ];

  // عناوين النوافذ الافتراضية لنفس الأدوات فوق — إشارة إضافية لو حد غيّر
  // اسم الملف التنفيذي بس سايب العنوان زي ما هو (الحالة الأشيع بكتير).
  static const _knownToolWindowTitleMarkers = <String>[
    'x64dbg', 'x32dbg',
    'ollydbg',
    'ida - ', // عنوان IDA بيبدأ بكده عادةً
    'cheat engine',
    'process hacker', 'system informer', // النافذة نفسها، مش اسم الملف
    'fiddler',
    'mitmproxy', 'mitmweb',
    'wireshark',
    'dnspy',
    'http debugger',
    'charles',
  ];

  /// فحص أدوات تحليل معروفة شغّالة على الجهاز، بالاسم أو بعنوان النافذة.
  /// الاتنين "fail-open": فشل أي منهم يرجّع false بهدوء بدل ما يكسر الفحص.
  static bool isKnownToolRunning() => detectKnownTool() != null;

  /// 🔒 [المرحلة 1 - بند 4] زي [isKnownToolRunning] لكن بيرجّع إشارة نصية
  /// بتقول إيه اللي اتطابق (`process:<marker>` أو `window:<marker>`) عشان تتبعت
  /// في تقارير الأمان وتعرف الـ false positives. الـ marker هو النمط من القايمة
  /// عندنا، مش اسم/عنوان فعلي من جهاز الطالب (فمفيش بيانات شخصية).
  /// null = مفيش حاجة.
  static String? detectKnownTool() {
    try {
      final names =
          Win32Bindings.listRunningProcessNames().map((n) => n.toLowerCase());
      for (final n in names) {
        for (final m in _knownToolProcessMarkers) {
          if (n.contains(m)) return 'process:$m';
        }
      }
    } catch (_) {}

    try {
      final titles = Win32Bindings.listTopLevelWindowTitles()
          .map((t) => t.toLowerCase());
      for (final t in titles) {
        for (final m in _knownToolWindowTitleMarkers) {
          if (t.contains(m)) return 'window:$m';
        }
      }
    } catch (_) {}

    return null;
  }

  // 🔒 [تخفيف false positives] أسماء DLLs معروفة لأوفرلاي/أدوات مراقبة أداء
  // شائعة جدًا على أجهزة عادية (مش أدوات اختراق)، بتتحقن في كل العمليات
  // الشغالة على الجهاز مش بس عندنا. الأسامي دي من الذاكرة ومش مجرّبة على
  // جهاز حقيقي، فخليها نقطة بداية مش قائمة نهائية — استخدم `moduleName` اللي
  // بيترجع من [hasUntrustedModule] (بيتسجّل عبر CrashReporter) عشان تعرف
  // بالظبط إيه اللي بيتحظر فعليًا عند المستخدمين وتزوّد القائمة دي بناءً عليه.
  static const _trustedThirdPartyModuleMarkers = <String>[
    'gameoverlayrenderer', // Steam Overlay (اسم شبه مؤكد ومستقر)
    'rtsshooks', // RivaTuner Statistics Server (MSI Afterburner وغيره)
    'discord_hook', 'discordhook', // Discord Overlay
    'nvoglv', 'nvspcap', // مكوّنات تراكب/تسجيل NVIDIA (أسماء تقريبية)
  ];

  /// 🔒 [المرحلة 2] نفس قايمة الاستثناءات بتتبعت للـ runner (C++) عشان فحص
  /// "DLL غير موثوق" native يستخدم نفس المصدر (مصدر واحد للقايمة).
  static List<String> get trustedModuleMarkers => _trustedThirdPartyModuleMarkers;

  // 🔒 [الجزء 2] أي DLL محمّل جوّه عمليتنا، مساره لازم يبدأ بمجلد التطبيق أو
  // بمجلد ويندوز (System32 / SysWOW64 / WinSxS وغيرهم تحت %SystemRoot%) —
  // إلا لو اسمه مطابق لقائمة الأدوات الشرعية الشائعة فوق. أي حاجة تانية
  // (Desktop، Temp، AppData، Downloads...) معناها حقن DLL — سواء عن طريق
  // Frida أو أي أداة تانية.
  //
  // بيرجّع اسم ومسار أول DLL غير موثوق اتلاقى (للتسجيل/التشخيص)، أو null لو
  // كله موثوق.
  static (String name, String path)? hasUntrustedModule() {
    try {
      final exePath = Win32Bindings.ownExecutablePath();
      if (exePath == null) return null; // مقدرناش نحدد: fail-open
      final lastSep = exePath.lastIndexOf('\\');
      if (lastSep < 0) return null;
      final appDir = exePath.substring(0, lastSep + 1).toLowerCase();

      final systemRoot = (Platform.environment['SystemRoot'] ??
              Platform.environment['windir'] ??
              r'C:\Windows')
          .toLowerCase();
      final windowsDir =
          systemRoot.endsWith('\\') ? systemRoot : '$systemRoot\\';

      bool isTrustedPath(String path) {
        final p = path.toLowerCase();
        return p.startsWith(appDir) || p.startsWith(windowsDir);
      }

      for (final module in Win32Bindings.listOwnProcessModulesWithPaths()) {
        final name = module.$1;
        final path = module.$2;
        if (path.isEmpty) continue; // مقدرناش نقرأ المسار: تجاهل، مش حظر
        if (isTrustedPath(path)) continue;
        final lowerName = name.toLowerCase();
        if (_trustedThirdPartyModuleMarkers.any(lowerName.contains)) {
          continue; // في الـ allowlist — تجاهل حتى لو مساره غريب
        }
        return (name, path);
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  /// IsDebuggerPresent + CheckRemoteDebuggerPresent + ProcessDebugPort معًا.
  static bool isDebuggerAttached() =>
      Win32Bindings.isDebuggerAttached() || Win32Bindings.hasDebugPort();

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
