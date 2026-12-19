// 🪟 استدعاءات Win32 مباشرة عبر dart:ffi — بدون أي كود C++ وبدون الاعتماد على
// حزمة win32 الخارجية (حتى نتحكم في كل تفصيلة بأنفسنا ونقدر نراجعها، خصوصًا
// إننا مش قادرين نجرب الكود على جهاز Windows فعلي قبل التسليم).
//
// كل دالة هنا بترجع قيمة "فشل آمن" (null / false) بدل ما ترمي استثناء للخارج؛
// المنطق اللي بينادي عليها هو المسؤول عن إعادة المحاولة أو تجاهل النتيجة.
library;

import 'dart:ffi' as ffi;
import 'package:ffi/ffi.dart';

/// بنية OSVERSIONINFOEXW الرسمية (ثابتة ومستقرة من عشرات السنين، موثّقة من
/// مايكروسوفت). مطلوبة لـ RtlGetVersion، اللي بترجع رقم الـ build الحقيقي
/// بغض النظر عن أي "توافق" في الـ manifest (على عكس GetVersionEx القديمة).
final class _OsVersionInfoExW extends ffi.Struct {
  @ffi.Uint32()
  external int dwOSVersionInfoSize;
  @ffi.Uint32()
  external int dwMajorVersion;
  @ffi.Uint32()
  external int dwMinorVersion;
  @ffi.Uint32()
  external int dwBuildNumber;
  @ffi.Uint32()
  external int dwPlatformId;
  @ffi.Array(128)
  external ffi.Array<ffi.Uint16> szCSDVersion;
  @ffi.Uint16()
  external int wServicePackMajor;
  @ffi.Uint16()
  external int wServicePackMinor;
  @ffi.Uint16()
  external int wSuiteMask;
  @ffi.Uint8()
  external int wProductType;
  @ffi.Uint8()
  external int wReserved;
}

typedef _RtlGetVersionNative = ffi.Int32 Function(ffi.Pointer<_OsVersionInfoExW>);
typedef _RtlGetVersionDart = int Function(ffi.Pointer<_OsVersionInfoExW>);

typedef _FindWindowWNative = ffi.Pointer<ffi.Void> Function(
    ffi.Pointer<Utf16>, ffi.Pointer<Utf16>);
typedef _FindWindowWDart = ffi.Pointer<ffi.Void> Function(
    ffi.Pointer<Utf16>, ffi.Pointer<Utf16>);

typedef _SetWindowDisplayAffinityNative = ffi.Int32 Function(
    ffi.Pointer<ffi.Void>, ffi.Uint32);
typedef _SetWindowDisplayAffinityDart = int Function(
    ffi.Pointer<ffi.Void>, int);

// 🔒 [الجزء 1] BOOL GetWindowDisplayAffinity(HWND hWnd, DWORD* pdwAffinity)
typedef _GetWindowDisplayAffinityNative = ffi.Int32 Function(
    ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Uint32>);
typedef _GetWindowDisplayAffinityDart = int Function(
    ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Uint32>);

typedef _IsDebuggerPresentNative = ffi.Int32 Function();
typedef _IsDebuggerPresentDart = int Function();

typedef _GetCurrentProcessNative = ffi.Pointer<ffi.Void> Function();
typedef _GetCurrentProcessDart = ffi.Pointer<ffi.Void> Function();

typedef _CheckRemoteDebuggerPresentNative = ffi.Int32 Function(
    ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Int32>);
typedef _CheckRemoteDebuggerPresentDart = int Function(
    ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Int32>);

typedef _RegOpenKeyExWNative = ffi.Int32 Function(
    ffi.Pointer<ffi.Void>,
    ffi.Pointer<Utf16>,
    ffi.Uint32,
    ffi.Uint32,
    ffi.Pointer<ffi.Pointer<ffi.Void>>);
typedef _RegOpenKeyExWDart = int Function(
    ffi.Pointer<ffi.Void>,
    ffi.Pointer<Utf16>,
    int,
    int,
    ffi.Pointer<ffi.Pointer<ffi.Void>>);

typedef _RegQueryValueExWNative = ffi.Int32 Function(
    ffi.Pointer<ffi.Void>,
    ffi.Pointer<Utf16>,
    ffi.Pointer<ffi.Uint32>,
    ffi.Pointer<ffi.Uint32>,
    ffi.Pointer<ffi.Uint8>,
    ffi.Pointer<ffi.Uint32>);
typedef _RegQueryValueExWDart = int Function(
    ffi.Pointer<ffi.Void>,
    ffi.Pointer<Utf16>,
    ffi.Pointer<ffi.Uint32>,
    ffi.Pointer<ffi.Uint32>,
    ffi.Pointer<ffi.Uint8>,
    ffi.Pointer<ffi.Uint32>);

typedef _RegCloseKeyNative = ffi.Int32 Function(ffi.Pointer<ffi.Void>);
typedef _RegCloseKeyDart = int Function(ffi.Pointer<ffi.Void>);

typedef _GetCurrentProcessIdNative = ffi.Uint32 Function();
typedef _GetCurrentProcessIdDart = int Function();

typedef _CreateToolhelp32SnapshotNative = ffi.Pointer<ffi.Void> Function(
    ffi.Uint32, ffi.Uint32);
typedef _CreateToolhelp32SnapshotDart = ffi.Pointer<ffi.Void> Function(
    int, int);

/// بنية MODULEENTRY32W الرسمية (ثابتة من عشرات السنين). محتاجينها بس عشان
/// اسم الموديول (szModule)، فمش محتاجين كل حقولها لقيمة فعلية — لكن لازم
/// تتطابق بالحجم والترتيب عشان الـ offsets تيجي صح.
final class _ModuleEntry32W extends ffi.Struct {
  @ffi.Uint32()
  external int dwSize;
  @ffi.Uint32()
  external int th32ModuleID;
  @ffi.Uint32()
  external int th32ProcessID;
  @ffi.Uint32()
  external int GlblcntUsage;
  @ffi.Uint32()
  external int ProccntUsage;
  external ffi.Pointer<ffi.Uint8> modBaseAddr;
  @ffi.Uint32()
  external int modBaseSize;
  external ffi.Pointer<ffi.Void> hModule;
  @ffi.Array(256) // MAX_MODULE_NAME32 + 1
  external ffi.Array<ffi.Uint16> szModule;
  @ffi.Array(260) // MAX_PATH
  external ffi.Array<ffi.Uint16> szExePath;
}

typedef _Module32FirstWNative = ffi.Int32 Function(
    ffi.Pointer<ffi.Void>, ffi.Pointer<_ModuleEntry32W>);
typedef _Module32FirstWDart = int Function(
    ffi.Pointer<ffi.Void>, ffi.Pointer<_ModuleEntry32W>);

typedef _Module32NextWNative = ffi.Int32 Function(
    ffi.Pointer<ffi.Void>, ffi.Pointer<_ModuleEntry32W>);
typedef _Module32NextWDart = int Function(
    ffi.Pointer<ffi.Void>, ffi.Pointer<_ModuleEntry32W>);

typedef _CloseHandleNative = ffi.Int32 Function(ffi.Pointer<ffi.Void>);
typedef _CloseHandleDart = int Function(ffi.Pointer<ffi.Void>);

/// غلاف صامت حول مكتبات Windows: لو التحميل نفسه فشل لأي سبب (بيئة غير
/// متوقعة)، كل الدوال العامة هنا بترجع "فشل آمن" بدل ما تكسّر التطبيق.
class Win32Bindings {
  Win32Bindings._();

  static const int wdaExcludeFromCapture = 0x00000011;
  static const int _keyQueryValue = 0x0001;
  static const int _th32csSnapModule = 0x00000008;
  static final ffi.Pointer<ffi.Void> hkeyLocalMachine =
      ffi.Pointer<ffi.Void>.fromAddress(0x80000002);

  static ffi.DynamicLibrary? _user32;
  static ffi.DynamicLibrary? _kernel32;
  static ffi.DynamicLibrary? _advapi32;
  static ffi.DynamicLibrary? _ntdll;

  static ffi.DynamicLibrary? _open(String name) {
    try {
      return ffi.DynamicLibrary.open(name);
    } catch (_) {
      return null;
    }
  }

  static ffi.DynamicLibrary? get _u32 => _user32 ??= _open('user32.dll');
  static ffi.DynamicLibrary? get _k32 => _kernel32 ??= _open('kernel32.dll');
  static ffi.DynamicLibrary? get _adv32 =>
      _advapi32 ??= _open('advapi32.dll');
  static ffi.DynamicLibrary? get _nt => _ntdll ??= _open('ntdll.dll');

  /// يحاول يطبّق حماية استبعاد الشاشة من أي تسجيل (OBS / Game Bar / Zoom
  /// share / أي أداة) على نافذة التطبيق نفسها. بيرجع true لو نجح. الفشل
  /// (مثلًا بناء Windows أقدم من 2004) يترجم إلى false، ومفيش استثناء بيتكسر
  /// منه التطبيق.
  static bool applyScreenCaptureProtection() {
    final user32 = _u32;
    if (user32 == null) return false;
    try {
      final findWindow = user32
          .lookupFunction<_FindWindowWNative, _FindWindowWDart>(
              'FindWindowW');
      final setAffinity = user32
          .lookupFunction<_SetWindowDisplayAffinityNative,
              _SetWindowDisplayAffinityDart>('SetWindowDisplayAffinity');

      // اسم الكلاس مُغيَّر عن قالب Flutter الافتراضي في win32_window.cpp
      // تحديدًا عشان نتجنب أي تطابق مع تطبيق Flutter آخر شغّال على نفس
      // الجهاز بنفس اسم الكلاس الافتراضي. العنوان "Medaad" من main.cpp.
      final classNamePtr = 'MedaadWindowsAppWindow'.toNativeUtf16();
      final titlePtr = 'Medaad'.toNativeUtf16();
      try {
        final hwnd = findWindow(classNamePtr, titlePtr);
        if (hwnd == ffi.nullptr) return false;
        final result = setAffinity(hwnd, wdaExcludeFromCapture);
        if (result != 0) _captureProtectionEverApplied = true;
        return result != 0;
      } finally {
        calloc.free(classNamePtr);
        calloc.free(titlePtr);
      }
    } catch (_) {
      return false;
    }
  }

  /// 🔒 [الجزء 1] true بس لو حماية منع التسجيل اتطبّقت بنجاح مرة على الأقل.
  /// بنستخدمها عشان نفرّق بين "الجهاز مش بيدعم الحماية أصلًا" (نكمّل عادي،
  /// زي ما كان مقصود من الأول) وبين "الحماية كانت شغالة واتشالت" (تلاعب).
  static bool _captureProtectionEverApplied = false;

  /// بيتأكد إن حماية منع التسجيل لسه مفعّلة على نافذة التطبيق، وبيعيد تطبيقها
  /// لو اتشالت.
  ///   - true  : الحماية شغالة (أو اتعادت وشغالة).
  ///   - false : كانت شغالة قبل كده، واتشالت، ومقدرناش نرجّعها (تلاعب مشتبه).
  ///   - null  : مقدرناش نحدد (النافذة مش لاقيينها / الحماية عمرها ما اتطبّقت
  ///             على الجهاز ده / خطأ) — ده "مفيش حكم" مش "فشل".
  static bool? verifyScreenCaptureProtection() {
    final user32 = _u32;
    if (user32 == null) return null;
    try {
      final findWindow = user32
          .lookupFunction<_FindWindowWNative, _FindWindowWDart>(
              'FindWindowW');
      final setAffinity = user32
          .lookupFunction<_SetWindowDisplayAffinityNative,
              _SetWindowDisplayAffinityDart>('SetWindowDisplayAffinity');
      final getAffinity = user32
          .lookupFunction<_GetWindowDisplayAffinityNative,
              _GetWindowDisplayAffinityDart>('GetWindowDisplayAffinity');

      final classNamePtr = 'MedaadWindowsAppWindow'.toNativeUtf16();
      final titlePtr = 'Medaad'.toNativeUtf16();
      final affinityPtr = calloc<ffi.Uint32>();
      try {
        final hwnd = findWindow(classNamePtr, titlePtr);
        if (hwnd == ffi.nullptr) return null;

        bool isProtected() =>
            getAffinity(hwnd, affinityPtr) != 0 &&
            affinityPtr.value == wdaExcludeFromCapture;

        if (isProtected()) {
          _captureProtectionEverApplied = true;
          return true;
        }

        // مش مفعّلة. نحاول نعيد تطبيقها ونقرأها تاني.
        setAffinity(hwnd, wdaExcludeFromCapture);
        if (isProtected()) {
          _captureProtectionEverApplied = true;
          return true;
        }

        // لسه مش مفعّلة: لو عمرها ما اشتغلت على الجهاز ده فمفيش حكم.
        return _captureProtectionEverApplied ? false : null;
      } finally {
        calloc.free(classNamePtr);
        calloc.free(titlePtr);
        calloc.free(affinityPtr);
      }
    } catch (_) {
      return null;
    }
  }

  /// رقم الـ build الحقيقي لويندوز (بغض النظر عن أي "توافق" في الـ
  /// manifest). null لو الاستدعاء فشل لأي سبب.
  static int? getWindowsBuildNumber() {
    final ntdll = _nt;
    if (ntdll == null) return null;
    try {
      final rtlGetVersion = ntdll
          .lookupFunction<_RtlGetVersionNative, _RtlGetVersionDart>(
              'RtlGetVersion');
      final info = calloc<_OsVersionInfoExW>();
      try {
        info.ref.dwOSVersionInfoSize = ffi.sizeOf<_OsVersionInfoExW>();
        final status = rtlGetVersion(info);
        if (status != 0) return null; // STATUS_SUCCESS == 0
        return info.ref.dwBuildNumber;
      } finally {
        calloc.free(info);
      }
    } catch (_) {
      return null;
    }
  }

  /// فحص مزدوج لوجود Debugger: IsDebuggerPresent (نفس الفحص اللي قالب
  /// Flutter الرسمي نفسه بيستخدمه في main.cpp لغرض تاني) +
  /// CheckRemoteDebuggerPresent (بيغطي حالات إضافية الأول وحده ما بيكتشفهاش).
  /// تعمدنا عدم قراءة PEB.BeingDebugged يدويًا (IsDebuggerPresent بيعمل بالظبط
  /// كده داخليًا) تجنبًا لحساب إزاحة (offset) يدوي معرّض للخطأ بلا اختبار.
  static bool isDebuggerAttached() {
    final kernel32 = _k32;
    if (kernel32 == null) return false;
    var detected = false;
    try {
      final isDebuggerPresent = kernel32
          .lookupFunction<_IsDebuggerPresentNative, _IsDebuggerPresentDart>(
              'IsDebuggerPresent');
      if (isDebuggerPresent() != 0) detected = true;
    } catch (_) {}
    if (detected) return true;
    try {
      final getCurrentProcess = kernel32
          .lookupFunction<_GetCurrentProcessNative, _GetCurrentProcessDart>(
              'GetCurrentProcess');
      final checkRemote = kernel32.lookupFunction<
          _CheckRemoteDebuggerPresentNative,
          _CheckRemoteDebuggerPresentDart>('CheckRemoteDebuggerPresent');
      final flag = calloc<ffi.Int32>();
      try {
        final proc = getCurrentProcess();
        final ok = checkRemote(proc, flag);
        if (ok != 0 && flag.value != 0) detected = true;
      } finally {
        calloc.free(flag);
      }
    } catch (_) {}
    return detected;
  }

  /// أسماء الموديولات (DLLs) المحمّلة داخل عمليتنا نفسها — مطلوبة لكشف حقن
  /// Frida (frida-agent.dll / frida-gadget.dll). قائمة فاضية لو الفحص فشل
  /// لأي سبب؛ مش استثناء بيوقف التطبيق.
  static List<String> listOwnProcessModuleNames() {
    final kernel32 = _k32;
    if (kernel32 == null) return const [];
    try {
      final getPid = kernel32.lookupFunction<_GetCurrentProcessIdNative,
          _GetCurrentProcessIdDart>('GetCurrentProcessId');
      final createSnapshot = kernel32.lookupFunction<
          _CreateToolhelp32SnapshotNative,
          _CreateToolhelp32SnapshotDart>('CreateToolhelp32Snapshot');
      final module32First = kernel32
          .lookupFunction<_Module32FirstWNative, _Module32FirstWDart>(
              'Module32FirstW');
      final module32Next = kernel32
          .lookupFunction<_Module32NextWNative, _Module32NextWDart>(
              'Module32NextW');
      final closeHandle = kernel32
          .lookupFunction<_CloseHandleNative, _CloseHandleDart>(
              'CloseHandle');

      final pid = getPid();
      final snapshot = createSnapshot(_th32csSnapModule, pid);
      // INVALID_HANDLE_VALUE == -1 (كل البتّات 1)
      if (snapshot == ffi.nullptr || snapshot.address == -1) return const [];

      final entry = calloc<_ModuleEntry32W>();
      final names = <String>[];
      try {
        entry.ref.dwSize = ffi.sizeOf<_ModuleEntry32W>();
        var ok = module32First(snapshot, entry) != 0;
        while (ok) {
          names.add(_readFixedUtf16Array(entry.ref.szModule, 256));
          // موثّق: لازم نعيد ضبط dwSize قبل كل نداء Next.
          entry.ref.dwSize = ffi.sizeOf<_ModuleEntry32W>();
          ok = module32Next(snapshot, entry) != 0;
        }
      } finally {
        calloc.free(entry);
        closeHandle(snapshot);
      }
      return names;
    } catch (_) {
      return const [];
    }
  }

  static String _readFixedUtf16Array(ffi.Array<ffi.Uint16> arr, int length) {
    final codeUnits = <int>[];
    for (var i = 0; i < length; i++) {
      final c = arr[i];
      if (c == 0) break;
      codeUnits.add(c);
    }
    return String.fromCharCodes(codeUnits);
  }

  /// قراءة قيمة REG_SZ من الـ registry. null لو المفتاح/القيمة مش موجودين
  /// أو حصل أي خطأ — "فشل القراءة" هنا معناه "نعتبرها مش موجودة"، مش خطأ
  /// نوقف عليه التطبيق.
  static String? readRegistryString(
    ffi.Pointer<ffi.Void> hive,
    String subKey,
    String valueName,
  ) {
    final advapi32 = _adv32;
    if (advapi32 == null) return null;
    try {
      final regOpenKeyExW = advapi32
          .lookupFunction<_RegOpenKeyExWNative, _RegOpenKeyExWDart>(
              'RegOpenKeyExW');
      final regQueryValueExW = advapi32
          .lookupFunction<_RegQueryValueExWNative, _RegQueryValueExWDart>(
              'RegQueryValueExW');
      final regCloseKey = advapi32
          .lookupFunction<_RegCloseKeyNative, _RegCloseKeyDart>(
              'RegCloseKey');

      final subKeyPtr = subKey.toNativeUtf16();
      final valueNamePtr = valueName.toNativeUtf16();
      final hKeyOut = calloc<ffi.Pointer<ffi.Void>>();
      ffi.Pointer<ffi.Void> hKey = ffi.nullptr;
      try {
        final openResult =
            regOpenKeyExW(hive, subKeyPtr, 0, _keyQueryValue, hKeyOut);
        if (openResult != 0) return null; // ERROR_SUCCESS == 0
        hKey = hKeyOut.value;

        final typeOut = calloc<ffi.Uint32>();
        final sizeOut = calloc<ffi.Uint32>();
        try {
          // الخطوة 1: الحجم المطلوب بس (lpData = null)
          var result = regQueryValueExW(
              hKey, valueNamePtr, ffi.nullptr, typeOut, ffi.nullptr, sizeOut);
          if (result != 0 || sizeOut.value == 0) return null;
          if (typeOut.value != 1) return null; // REG_SZ فقط

          // +2 بايت احتياط: القيم في الـ registry مش مضمون تكون منتهية بـ
          // null دايمًا حسب توثيق مايكروسوفت نفسها.
          final byteSize = sizeOut.value;
          final dataBuf = calloc<ffi.Uint8>(byteSize + 2);
          try {
            result = regQueryValueExW(
                hKey, valueNamePtr, ffi.nullptr, typeOut, dataBuf, sizeOut);
            if (result != 0) return null;

            final charCount = byteSize ~/ 2;
            final u16 = dataBuf.cast<ffi.Uint16>();
            final codeUnits = <int>[];
            for (var i = 0; i < charCount; i++) {
              final c = u16[i];
              if (c == 0) break;
              codeUnits.add(c);
            }
            return String.fromCharCodes(codeUnits);
          } finally {
            calloc.free(dataBuf);
          }
        } finally {
          calloc.free(typeOut);
          calloc.free(sizeOut);
        }
      } finally {
        calloc.free(subKeyPtr);
        calloc.free(valueNamePtr);
        calloc.free(hKeyOut);
        if (hKey != ffi.nullptr) regCloseKey(hKey);
      }
    } catch (_) {
      return null;
    }
  }
}
