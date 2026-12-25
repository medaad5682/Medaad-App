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

// 🔒 [المرحلة 1 - بند 6] DWORD GetExtendedTcpTable(PVOID pTcpTable, PDWORD
// pdwSize, BOOL bOrder, ULONG ulAf, TCP_TABLE_CLASS TableClass, ULONG Reserved)
typedef _GetExtendedTcpTableNative = ffi.Uint32 Function(
    ffi.Pointer<ffi.Void>,
    ffi.Pointer<ffi.Uint32>,
    ffi.Int32,
    ffi.Uint32,
    ffi.Int32,
    ffi.Uint32);
typedef _GetExtendedTcpTableDart = int Function(ffi.Pointer<ffi.Void>,
    ffi.Pointer<ffi.Uint32>, int, int, int, int);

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

// 🔒 [الجزء 2] بنية PROCESSENTRY32W الرسمية — نفس منطق _ModuleEntry32W فوق
// (الحجم والترتيب لازم يتطابقوا مع تعريف مايكروسوفت بالظبط، حتى لو مش كل
// الحقول محتاجينها). th32DefaultHeapID نوعه ULONG_PTR (حجم المؤشر)، فبنستخدم
// UintPtr عشان يتطابق صح على أي معمارية.
final class _ProcessEntry32W extends ffi.Struct {
  @ffi.Uint32()
  external int dwSize;
  @ffi.Uint32()
  external int cntUsage;
  @ffi.Uint32()
  external int th32ProcessID;
  @ffi.UintPtr()
  external int th32DefaultHeapID;
  @ffi.Uint32()
  external int th32ModuleID;
  @ffi.Uint32()
  external int cntThreads;
  @ffi.Uint32()
  external int th32ParentProcessID;
  @ffi.Int32()
  external int pcPriClassBase;
  @ffi.Uint32()
  external int dwFlags;
  @ffi.Array(260) // MAX_PATH
  external ffi.Array<ffi.Uint16> szExeFile;
}

typedef _Process32FirstWNative = ffi.Int32 Function(
    ffi.Pointer<ffi.Void>, ffi.Pointer<_ProcessEntry32W>);
typedef _Process32FirstWDart = int Function(
    ffi.Pointer<ffi.Void>, ffi.Pointer<_ProcessEntry32W>);

typedef _Process32NextWNative = ffi.Int32 Function(
    ffi.Pointer<ffi.Void>, ffi.Pointer<_ProcessEntry32W>);
typedef _Process32NextWDart = int Function(
    ffi.Pointer<ffi.Void>, ffi.Pointer<_ProcessEntry32W>);

// 🔒 [الجزء 2] DWORD GetModuleFileNameW(HMODULE hModule, LPWSTR, DWORD) —
// hModule = NULL بيرجع مسار الـ exe الحالي نفسه.
typedef _GetModuleFileNameWNative = ffi.Uint32 Function(
    ffi.Pointer<ffi.Void>, ffi.Pointer<Utf16>, ffi.Uint32);
typedef _GetModuleFileNameWDart = int Function(
    ffi.Pointer<ffi.Void>, ffi.Pointer<Utf16>, int);

// 🔒 [الجزء 2] NTSTATUS NtQueryInformationProcess(HANDLE, PROCESSINFOCLASS,
// PVOID, ULONG, PULONG) — بنستخدمها بس لـ ProcessDebugPort (= 7)، فحص إضافي
// لوجود debugger (بيغطي حالات IsDebuggerPresent/CheckRemoteDebuggerPresent
// ممكن يتجاوزوها بيها بعض الأدوات، وده فحص إضافي مستقل عنهم).
typedef _NtQueryInformationProcessNative = ffi.Int32 Function(
    ffi.Pointer<ffi.Void>,
    ffi.Int32,
    ffi.Pointer<ffi.UintPtr>,
    ffi.Uint32,
    ffi.Pointer<ffi.Uint32>);
typedef _NtQueryInformationProcessDart = int Function(
    ffi.Pointer<ffi.Void>,
    int,
    ffi.Pointer<ffi.UintPtr>,
    int,
    ffi.Pointer<ffi.Uint32>);

// 🔒 [الجزء 2] BOOL EnumWindows(WNDENUMPROC, LPARAM) + GetWindowTextW —
// أول callback من Windows بيرجع لكود Dart في المشروع ده. الـ callback نفسه
// لازم يكون دالة ثابتة (static/top-level) بلا closure حسب قيود
// Pointer.fromFunction، فبنجمّع النتائج في متغيّر static مؤقت (_windowTitles)
// بين بداية ونهاية كل استدعاء — آمن لأن SecurityMonitor أصلاً بيمنع تشغيل
// أكتر من فحص في نفس الوقت (_checking).
typedef _EnumWindowsNative = ffi.Int32 Function(
    ffi.Pointer<ffi.NativeFunction<_EnumWindowsProcNative>>, ffi.IntPtr);
typedef _EnumWindowsDart = int Function(
    ffi.Pointer<ffi.NativeFunction<_EnumWindowsProcNative>>, int);
typedef _EnumWindowsProcNative = ffi.Int32 Function(
    ffi.Pointer<ffi.Void>, ffi.IntPtr);

typedef _GetWindowTextWNative = ffi.Int32 Function(
    ffi.Pointer<ffi.Void>, ffi.Pointer<Utf16>, ffi.Int32);
typedef _GetWindowTextWDart = int Function(
    ffi.Pointer<ffi.Void>, ffi.Pointer<Utf16>, int);

// 🔒 [تشديد] DWORD GetWindowThreadProcessId(HWND, LPDWORD) — عشان نعرف أي
// عملية بتملك نافذة معيّنة. BOOL GetClassNameW(HWND, LPWSTR, int) — عشان
// نتأكد إنها نافذتنا تحديدًا (اسم الكلاس) مش أي نافذة تانية ملك نفس
// العملية بالصدفة.
typedef _GetWindowThreadProcessIdNative = ffi.Uint32 Function(
    ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Uint32>);
typedef _GetWindowThreadProcessIdDart = int Function(
    ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Uint32>);
typedef _GetClassNameWNative = ffi.Int32 Function(
    ffi.Pointer<ffi.Void>, ffi.Pointer<Utf16>, ffi.Int32);
typedef _GetClassNameWDart = int Function(
    ffi.Pointer<ffi.Void>, ffi.Pointer<Utf16>, int);

// 🔒 [الجزء 4] فرض ملء الشاشة + البقاء فوق كل النوافذ + رصد فقد التركيز،
// لحظة تشغيل فيديو محمي.

final class _Rect32 extends ffi.Struct {
  @ffi.Int32()
  external int left;
  @ffi.Int32()
  external int top;
  @ffi.Int32()
  external int right;
  @ffi.Int32()
  external int bottom;
}

final class _MonitorInfo extends ffi.Struct {
  @ffi.Uint32()
  external int cbSize;
  external _Rect32 rcMonitor;
  external _Rect32 rcWork;
  @ffi.Uint32()
  external int dwFlags;
}

typedef _GetWindowLongPtrWNative = ffi.IntPtr Function(
    ffi.Pointer<ffi.Void>, ffi.Int32);
typedef _GetWindowLongPtrWDart = int Function(ffi.Pointer<ffi.Void>, int);

typedef _SetWindowLongPtrWNative = ffi.IntPtr Function(
    ffi.Pointer<ffi.Void>, ffi.Int32, ffi.IntPtr);
typedef _SetWindowLongPtrWDart = int Function(
    ffi.Pointer<ffi.Void>, int, int);

typedef _GetWindowRectNative = ffi.Int32 Function(
    ffi.Pointer<ffi.Void>, ffi.Pointer<_Rect32>);
typedef _GetWindowRectDart = int Function(
    ffi.Pointer<ffi.Void>, ffi.Pointer<_Rect32>);

typedef _SetWindowPosNative = ffi.Int32 Function(
    ffi.Pointer<ffi.Void>,
    ffi.Pointer<ffi.Void>,
    ffi.Int32,
    ffi.Int32,
    ffi.Int32,
    ffi.Int32,
    ffi.Uint32);
typedef _SetWindowPosDart = int Function(ffi.Pointer<ffi.Void>,
    ffi.Pointer<ffi.Void>, int, int, int, int, int);

typedef _MonitorFromWindowNative = ffi.Pointer<ffi.Void> Function(
    ffi.Pointer<ffi.Void>, ffi.Uint32);
typedef _MonitorFromWindowDart = ffi.Pointer<ffi.Void> Function(
    ffi.Pointer<ffi.Void>, int);

typedef _GetMonitorInfoWNative = ffi.Int32 Function(
    ffi.Pointer<ffi.Void>, ffi.Pointer<_MonitorInfo>);
typedef _GetMonitorInfoWDart = int Function(
    ffi.Pointer<ffi.Void>, ffi.Pointer<_MonitorInfo>);

typedef _GetForegroundWindowNative = ffi.Pointer<ffi.Void> Function();
typedef _GetForegroundWindowDart = ffi.Pointer<ffi.Void> Function();

// 🚪 [زرار الإغلاق] PostMessageW(hwnd, WM_CLOSE, 0, 0)
typedef _PostMessageWNative = ffi.Int32 Function(
    ffi.Pointer<ffi.Void>, ffi.Uint32, ffi.UintPtr, ffi.IntPtr);
typedef _PostMessageWDart = int Function(
    ffi.Pointer<ffi.Void>, int, int, int);

/// غلاف صامت حول مكتبات Windows: لو التحميل نفسه فشل لأي سبب (بيئة غير
/// متوقعة)، كل الدوال العامة هنا بترجع "فشل آمن" بدل ما تكسّر التطبيق.
class Win32Bindings {
  Win32Bindings._();

  static const int wdaExcludeFromCapture = 0x00000011;
  static const int _keyQueryValue = 0x0001;
  static const int _th32csSnapModule = 0x00000008;
  static const int _th32csSnapProcess = 0x00000002; // 🔒 [الجزء 2]
  static final ffi.Pointer<ffi.Void> hkeyLocalMachine =
      ffi.Pointer<ffi.Void>.fromAddress(0x80000002);

  static ffi.DynamicLibrary? _user32;
  static ffi.DynamicLibrary? _kernel32;
  static ffi.DynamicLibrary? _advapi32;
  static ffi.DynamicLibrary? _ntdll;
  static ffi.DynamicLibrary? _iphlpapi;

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
  static ffi.DynamicLibrary? get _iphlp =>
      _iphlpapi ??= _open('iphlpapi.dll');

  /// 🔒 [تشديد] مخزن نتيجة التعداد الحالي لـ [_findOwnWindowByPid] — نفس قيد
  /// static بسبب [ffi.Pointer.fromFunction] اللي منع أي closure.
  static ffi.Pointer<ffi.Void>? _ownWindowFound;

  /// callback تعداد النوافذ لـ [_findOwnWindowByPid]. [lParam] هو PID
  /// عمليتنا (ممرّر من المستدعي، مش متغيّر static منفصل). بيوقف التعداد أول
  /// ما يلاقي نافذة مستوى أعلى ملك نفس الـ PID وباسم كلاس نافذتنا
  /// ("MedaadWindowsAppWindow"، مُسجَّل في win32_window.cpp).
  static int _findOwnWindowCallback(ffi.Pointer<ffi.Void> hwnd, int lParam) {
    try {
      final user32 = _enumUser32;
      if (user32 == null) return 0;

      final getWindowThreadProcessId = user32.lookupFunction<
          _GetWindowThreadProcessIdNative,
          _GetWindowThreadProcessIdDart>('GetWindowThreadProcessId');
      final pidOut = calloc<ffi.Uint32>();
      int pid;
      try {
        getWindowThreadProcessId(hwnd, pidOut);
        pid = pidOut.value;
      } finally {
        calloc.free(pidOut);
      }
      if (pid != lParam) return 1; // نافذة عملية تانية — كمّل التعداد

      final getClassNameW = user32
          .lookupFunction<_GetClassNameWNative, _GetClassNameWDart>(
              'GetClassNameW');
      const bufLen = 256;
      final buf = calloc<ffi.Uint16>(bufLen);
      try {
        final len = getClassNameW(hwnd, buf.cast<Utf16>(), bufLen);
        if (len > 0 &&
            _readUtf16Buffer(buf, len) == 'MedaadWindowsAppWindow') {
          _ownWindowFound = hwnd;
          return 0; // لقيناها — وقف التعداد
        }
      } finally {
        calloc.free(buf);
      }
    } catch (_) {
      // تجاهل أي خطأ في نافذة واحدة ونكمل الباقي.
    }
    return 1;
  }

  /// 🔒 [تشديد] نافذة التطبيق الرئيسية: أول نافذة مستوى أعلى (top-level)
  /// بيملكها عمليتنا (بـ PID) وباسم الكلاس الصحيح — بدل [FindWindowW] القديم
  /// اللي كان بيدوّر بالاسم والعنوان بس على مستوى الجهاز كله.
  ///
  /// ليه ده أهم: FindWindowW بيرجّع أول نافذة مطابقة في أي عملية، فأي عملية
  /// تانية شغّالة على نفس الجهاز تقدر تعمل نافذة بنفس الاسم والعنوان (decoy)
  /// بسهولة، وتخلّي الفحص القديم يطبّق أو يتحقق من الحماية على نافذة
  /// الدخيل بدل نافذتنا الحقيقية — فتبقى نافذتنا الفعلية فاضية من غير حماية
  /// من غير ما حد يلاحظ. مطابقة PID مع اسم الكلاس مش ممكن تتزوّر من عملية
  /// تانية من غير ما تحقن كود جوّه عمليتنا هي نفسها (وده مغطّى بفحوصات
  /// تانية: untrusted_module / Frida).
  ///
  /// null لو مقدرناش نحدد PID عمليتنا، أو مفيش نافذة مطابقة دلوقتي.
  static ffi.Pointer<ffi.Void>? _findOwnWindowByPid(ffi.DynamicLibrary user32) {
    final pid = currentProcessId();
    if (pid == 0) return null;
    _enumUser32 = user32;
    _ownWindowFound = null;
    try {
      final enumWindows = user32
          .lookupFunction<_EnumWindowsNative, _EnumWindowsDart>(
              'EnumWindows');
      final callback = ffi.Pointer.fromFunction<_EnumWindowsProcNative>(
          _findOwnWindowCallback, 0 /* exceptionalReturn: وقف بأمان */);
      enumWindows(callback, pid);
      return _ownWindowFound;
    } catch (_) {
      return null;
    } finally {
      _ownWindowFound = null;
    }
  }

  /// يحاول يطبّق حماية استبعاد الشاشة من أي تسجيل (OBS / Game Bar / Zoom
  /// share / أي أداة) على نافذة التطبيق نفسها. بيرجع true لو نجح. الفشل
  /// (مثلًا بناء Windows أقدم من 2004) يترجم إلى false، ومفيش استثناء بيتكسر
  /// منه التطبيق.
  static bool applyScreenCaptureProtection() {
    final user32 = _u32;
    if (user32 == null) return false;
    try {
      final setAffinity = user32
          .lookupFunction<_SetWindowDisplayAffinityNative,
              _SetWindowDisplayAffinityDart>('SetWindowDisplayAffinity');

      final hwnd = _findOwnWindowByPid(user32);
      if (hwnd == null) return false;
      final result = setAffinity(hwnd, wdaExcludeFromCapture);
      if (result != 0) _captureProtectionEverApplied = true;
      return result != 0;
    } catch (_) {
      return false;
    }
  }

  /// 🔒 [تشديد] ملحوظة تاريخية: الحقل ده كان بيتستخدم قبل كده عشان نفرّق بين
  /// "الجهاز مش بيدعم الحماية أصلًا" (كان بيتعامل كـ "مفيش حكم") وبين "كانت
  /// شغالة واتشالت". بطلب صريح، بقى الفرق ده ملوش لازمة: main.dart أصلًا
  /// بيرفض يفتح التطبيق خالص على أي ويندوز أقدم من build يدعم الـ API ده
  /// (راجع `_minimumWindowsBuild` هناك)، فأي جهاز وصل للنقطة دي المفروض يدعمها
  /// فعلًا — وأي فشل في تفعيلها بقى تلاعب مشتبه بغض النظر عن التاريخ، مش عذر
  /// "جهاز قديم". الحقل فاضل موجود لحد لو احتجته لاحقًا، لكن مابيأثرش على
  /// القرار تحت بعد كده.
  static bool _captureProtectionEverApplied = false;

  /// بيتأكد إن حماية منع التسجيل لسه مفعّلة على نافذة التطبيق، وبيعيد تطبيقها
  /// لو اتشالت.
  ///   - true  : الحماية شغالة (أو اتعادت وشغالة).
  ///   - false : مش شغالة دلوقتي ومقدرناش نرجّعها بإعادة المحاولة — سواء كانت
  ///             شغالة قبل كده واتشالت (تلاعب واضح)، أو فشلت من الأساس رغم إن
  ///             الجهاز المفروض يدعمها (بعد تشديد الفحص، النتيجتين بقوا نفس
  ///             الحكم: حظر).
  ///   - null  : مقدرناش حتى نحاول نحدد (user32 مش متاح، أو النافذة نفسها مش
  ///             لاقيينها) — ده الحالة الوحيدة المتبقية اللي "مفيش حكم" فيها.
  static bool? verifyScreenCaptureProtection() {
    final user32 = _u32;
    if (user32 == null) return null;
    try {
      final setAffinity = user32
          .lookupFunction<_SetWindowDisplayAffinityNative,
              _SetWindowDisplayAffinityDart>('SetWindowDisplayAffinity');
      final getAffinity = user32
          .lookupFunction<_GetWindowDisplayAffinityNative,
              _GetWindowDisplayAffinityDart>('GetWindowDisplayAffinity');

      final affinityPtr = calloc<ffi.Uint32>();
      try {
        final hwnd = _findOwnWindowByPid(user32);
        // 🔒 [تشديد] من قبل كده كان بيرجّع null ("مفيش حكم") لو مش لاقي
        // النافذة، وده بيتعامل كـ "سليم" في SecurityMonitor (بيصفّر عداد
        // المحاولات). دلوقتي التطبيق أصلًا فاتح وشغّال وقت ما الفحص الدوري ده
        // بيتنادى، فمش لاقيينها معناها الحماية ضاعت (اتشالت، أو اتبدّلت نافذة
        // الدخيل بدل الحقيقية) — فبيترجم لـ false زي أي فشل تاني، وSecurityMonitor
        // بيحجب بعد تكراره مرتين (زي أي إشارة قوية تانية).
        if (hwnd == null) return false;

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

        // 🔒 [تشديد] لسه مش مفعّلة حتى بعد إعادة المحاولة = حظر مباشر، من غير
        // أي استثناء لو الجهاز "مش بيدعمها" (main.dart أصلًا مايسمحش لجهاز
        // زي ده يوصل هنا — راجع التعليق فوق).
        return false;
      } finally {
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

  /// 🔒 [الجزء 2] زي [_readFixedUtf16Array] لكن لبفر مخصّص بـ calloc (نوعه
  /// Pointer<Uint16>، مختلف عن Array<Uint16> بتاع حقول الـ struct فوق).
  /// [length] هنا هو عدد الحروف المرجوع من الـ API نفسها (GetWindowTextW /
  /// GetModuleFileNameW)، مش بنفتش عن null terminator يدويًا.
  static String _readUtf16Buffer(ffi.Pointer<ffi.Uint16> buf, int length) {
    if (length <= 0) return '';
    return String.fromCharCodes(buf.asTypedList(length));
  }

  // ───────────────────── 🔒 [الجزء 2] ─────────────────────

  /// أسماء ملفات exe لكل العمليات الشغّالة على الجهاز (مش عمليتنا بس). قائمة
  /// فاضية لو الفحص فشل — فشل آمن زي باقي الدوال هنا.
  static List<String> listRunningProcessNames() {
    final kernel32 = _k32;
    if (kernel32 == null) return const [];
    try {
      final createSnapshot = kernel32.lookupFunction<
          _CreateToolhelp32SnapshotNative,
          _CreateToolhelp32SnapshotDart>('CreateToolhelp32Snapshot');
      final process32First = kernel32
          .lookupFunction<_Process32FirstWNative, _Process32FirstWDart>(
              'Process32FirstW');
      final process32Next = kernel32
          .lookupFunction<_Process32NextWNative, _Process32NextWDart>(
              'Process32NextW');
      final closeHandle = kernel32
          .lookupFunction<_CloseHandleNative, _CloseHandleDart>(
              'CloseHandle');

      // th32ProcessID = 0 مع TH32CS_SNAPPROCESS بيرجع لقطة لكل العمليات.
      final snapshot = createSnapshot(_th32csSnapProcess, 0);
      if (snapshot == ffi.nullptr || snapshot.address == -1) return const [];

      final entry = calloc<_ProcessEntry32W>();
      final names = <String>[];
      try {
        entry.ref.dwSize = ffi.sizeOf<_ProcessEntry32W>();
        var ok = process32First(snapshot, entry) != 0;
        while (ok) {
          names.add(_readFixedUtf16Array(entry.ref.szExeFile, 260));
          entry.ref.dwSize = ffi.sizeOf<_ProcessEntry32W>();
          ok = process32Next(snapshot, entry) != 0;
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

  /// نفس [listOwnProcessModuleNames] لكن بترجع الاسم **والمسار الكامل** معًا
  /// (szExePath موجود أصلًا في MODULEENTRY32W فوق). مطلوب للتحقق إن كل DLL
  /// محمّل جوّه عمليتنا جاي من مكان موثوق (مجلد التطبيق / System32 / ...).
  static List<(String name, String path)> listOwnProcessModulesWithPaths() {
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
      if (snapshot == ffi.nullptr || snapshot.address == -1) return const [];

      final entry = calloc<_ModuleEntry32W>();
      final results = <(String, String)>[];
      try {
        entry.ref.dwSize = ffi.sizeOf<_ModuleEntry32W>();
        var ok = module32First(snapshot, entry) != 0;
        while (ok) {
          results.add((
            _readFixedUtf16Array(entry.ref.szModule, 256),
            _readFixedUtf16Array(entry.ref.szExePath, 260),
          ));
          entry.ref.dwSize = ffi.sizeOf<_ModuleEntry32W>();
          ok = module32Next(snapshot, entry) != 0;
        }
      } finally {
        calloc.free(entry);
        closeHandle(snapshot);
      }
      return results;
    } catch (_) {
      return const [];
    }
  }

  /// المسار الكامل للملف التنفيذي الحالي (exe بتاعنا نفسه). null لو فشل.
  static String? ownExecutablePath() {
    final kernel32 = _k32;
    if (kernel32 == null) return null;
    try {
      final getModuleFileNameW = kernel32.lookupFunction<
          _GetModuleFileNameWNative, _GetModuleFileNameWDart>(
              'GetModuleFileNameW');
      const bufLen = 1024; // أكبر من MAX_PATH احتياطًا لمسارات \\?\ الطويلة
      final buf = calloc<ffi.Uint16>(bufLen);
      try {
        final written = getModuleFileNameW(
            ffi.nullptr, buf.cast<Utf16>(), bufLen);
        if (written == 0) return null;
        return _readUtf16Buffer(buf, written > bufLen ? bufLen : written);
      } finally {
        calloc.free(buf);
      }
    } catch (_) {
      return null;
    }
  }

  /// ProcessDebugPort عبر NtQueryInformationProcess: إشارة إضافية مستقلة عن
  /// IsDebuggerPresent/CheckRemoteDebuggerPresent لوجود debugger. بعض أدوات
  /// الـ anti-anti-debug (زي ScyllaHide) بتخفي الاتنين التانيين بس ممكن تنسى
  /// الفحص ده أو تفشل فيه — فحص إضافي بسيط ومجاني.
  static bool hasDebugPort() {
    final ntdll = _nt;
    final kernel32 = _k32;
    if (ntdll == null || kernel32 == null) return false;
    try {
      const processDebugPort = 7;
      final getCurrentProcess = kernel32
          .lookupFunction<_GetCurrentProcessNative, _GetCurrentProcessDart>(
              'GetCurrentProcess');
      final ntQueryInformationProcess = ntdll.lookupFunction<
          _NtQueryInformationProcessNative,
          _NtQueryInformationProcessDart>('NtQueryInformationProcess');

      final portOut = calloc<ffi.UintPtr>();
      try {
        final proc = getCurrentProcess();
        final status = ntQueryInformationProcess(
            proc, processDebugPort, portOut, ffi.sizeOf<ffi.UintPtr>(),
            ffi.nullptr);
        // STATUS_SUCCESS == 0. قيمة غير صفرية لـ portOut تعني إن فيه debug
        // port متربط بالعملية، يعني فيه debugger.
        return status == 0 && portOut.value != 0;
      } finally {
        calloc.free(portOut);
      }
    } catch (_) {
      return false;
    }
  }

  /// مخزن مؤقت لعناوين النوافذ أثناء استدعاء EnumWindows الحالي فقط — لازم
  /// يكون static (قيود Pointer.fromFunction بتمنع الـ closures). بيتصفّر في
  /// بداية كل استدعاء لـ [listTopLevelWindowTitles] ومينفعش نفس الوقت تشغيل
  /// فحص تاني بيستخدمه (SecurityMonitor بيضمن كده عبر _checking أصلًا).
  static final List<String> _windowTitlesBuffer = <String>[];
  static ffi.DynamicLibrary? _enumUser32; // نفس user32 المستخدم فوق

  static int _enumWindowsCallback(ffi.Pointer<ffi.Void> hwnd, int lParam) {
    try {
      final user32 = _enumUser32;
      if (user32 == null) return 0; // وقف فورًا — ما تقدرش تكمل من غيره
      final getWindowTextW = user32
          .lookupFunction<_GetWindowTextWNative, _GetWindowTextWDart>(
              'GetWindowTextW');
      const bufLen = 256;
      final buf = calloc<ffi.Uint16>(bufLen);
      try {
        final len = getWindowTextW(hwnd, buf.cast<Utf16>(), bufLen);
        if (len > 0) {
          _windowTitlesBuffer.add(_readUtf16Buffer(buf, len));
        }
      } finally {
        calloc.free(buf);
      }
    } catch (_) {
      // تجاهل أي خطأ في نافذة واحدة ونكمل الباقي.
    }
    // حد أقصى 2000 نافذة احتياطًا (مينفعش حلقة لا نهائية تستهلك الذاكرة).
    if (_windowTitlesBuffer.length >= 2000) return 0;
    return 1; // كمّل التعداد.
  }

  /// عناوين كل النوافذ الظاهرة على مستوى الشاشة (مش بس عمليتنا). قائمة فاضية
  /// لو الفحص فشل. ⚠️ أول استخدام لـ native callback في المشروع ده
  /// (Pointer.fromFunction) — غير مُختبر على جهاز Windows فعلي، لازم يتجرّب
  /// كويس قبل الاعتماد عليه (لو فشل بأي شكل، الفحص بيرجع قائمة فاضية بأمان
  /// بدل ما يكسر التطبيق، بس برضو محتاج تتأكد إنه فعلاً بيلاقي نوافذ).
  static List<String> listTopLevelWindowTitles() {
    final user32 = _u32;
    if (user32 == null) return const [];
    _enumUser32 = user32;
    _windowTitlesBuffer.clear();
    try {
      final enumWindows = user32
          .lookupFunction<_EnumWindowsNative, _EnumWindowsDart>(
              'EnumWindows');
      final callback = ffi.Pointer.fromFunction<_EnumWindowsProcNative>(
          _enumWindowsCallback, 0 /* exceptionalReturn: وقف التعداد بأمان */);
      enumWindows(callback, 0);
      return List<String>.from(_windowTitlesBuffer);
    } catch (_) {
      return const [];
    } finally {
      _windowTitlesBuffer.clear();
    }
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

  /// قراءة قيمة رقمية (REG_QWORD / REG_DWORD / REG_BINARY حتى 8 بايت، little-endian)
  /// من الـ registry. بنستخدمها لحجم ذاكرة كارت الشاشة
  /// (HardwareInformation.qwMemorySize). null لو المفتاح/القيمة مش موجودين
  /// أو حصل أي خطأ — نفس فلسفة readRegistryString.
  static int? readRegistryInt(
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
        if (openResult != 0) return null;
        hKey = hKeyOut.value;

        final typeOut = calloc<ffi.Uint32>();
        final sizeOut = calloc<ffi.Uint32>();
        try {
          var result = regQueryValueExW(
              hKey, valueNamePtr, ffi.nullptr, typeOut, ffi.nullptr, sizeOut);
          if (result != 0 || sizeOut.value == 0) return null;

          final type = typeOut.value; // 3 = BINARY, 4 = DWORD, 11 = QWORD
          if (type != 3 && type != 4 && type != 11) return null;
          final byteSize = sizeOut.value;
          if (byteSize > 8) return null;

          final dataBuf = calloc<ffi.Uint8>(8);
          try {
            sizeOut.value = 8;
            result = regQueryValueExW(
                hKey, valueNamePtr, ffi.nullptr, typeOut, dataBuf, sizeOut);
            if (result != 0) return null;

            final n = sizeOut.value > 8 ? 8 : sizeOut.value;
            var value = 0;
            for (var i = n - 1; i >= 0; i--) {
              value = (value << 8) | dataBuf[i];
            }
            return value;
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

  // ───────────────────── 🔒 [الجزء 4] ─────────────────────

  static const int _gwlStyle = -16;
  static const int _wsPopup = 0x80000000;
  static const int _wsOverlappedWindow = 0x00CF0000;
  static const int _swpFrameChanged = 0x0020;
  static const int _monitorDefaultToNearest = 0x00000002;

  /// الإعدادات الأصلية لستايل وحجم نافذة التطبيق، قبل ما ندخل "وضع التركيز
  /// الإجباري" — عشان نرجّعها زي ما كانت بالظبط لما الفيديو يتوقف. null يعني
  /// "مفيش وضع مفعّل دلوقتي" (إما لسه ما اتفعّلش، أو فعّلناه وبعدين رجّعناه).
  static int? _savedStyle;
  static int? _savedLeft, _savedTop, _savedWidth, _savedHeight;

  static ffi.Pointer<ffi.Void>? _findOwnWindow(ffi.DynamicLibrary user32) {
    final findWindow = user32
        .lookupFunction<_FindWindowWNative, _FindWindowWDart>('FindWindowW');
    final classNamePtr = 'MedaadWindowsAppWindow'.toNativeUtf16();
    final titlePtr = 'Medaad'.toNativeUtf16();
    try {
      final hwnd = findWindow(classNamePtr, titlePtr);
      return hwnd == ffi.nullptr ? null : hwnd;
    } finally {
      calloc.free(classNamePtr);
      calloc.free(titlePtr);
    }
  }

  /// بيشيل الإطار والعنوان، يملي شاشة المونيتور اللي النافذة عليها، ويخليها
  /// فوق كل حاجة تانية (topmost). بيحفظ الوضع القديم عشان [exitKioskMode].
  /// بيرجّع true لو نجح، false لو فشل لأي سبب (fail-open: الفيديو يكمّل
  /// عادي من غير الوضع ده بدل ما يتوقف).
  ///
  /// ⚠️ ده تعديل على نافذة التطبيق نفسها وقت التشغيل، غير مُختبر على جهاز
  /// حقيقي. لو فيه باگ في الاستعادة ([exitKioskMode])، أسوأ سيناريو هو إن
  /// النافذة تفضل بملء الشاشة/فوق كل حاجة بعد غلق الفيديو لحد ما تتقفل
  /// وتتفتح تاني — مزعج لكن مش خطر، وبينحل بـ Alt+F4 أو من شريط المهام.
  static bool enterKioskMode() {
    final user32 = _u32;
    if (user32 == null) return false;
    try {
      final hwnd = _findOwnWindow(user32);
      if (hwnd == null) return false;

      final getWindowLongPtrW = user32.lookupFunction<
          _GetWindowLongPtrWNative, _GetWindowLongPtrWDart>(
          'GetWindowLongPtrW');
      final setWindowLongPtrW = user32.lookupFunction<
          _SetWindowLongPtrWNative, _SetWindowLongPtrWDart>(
          'SetWindowLongPtrW');
      final getWindowRect = user32
          .lookupFunction<_GetWindowRectNative, _GetWindowRectDart>(
              'GetWindowRect');
      final setWindowPos = user32
          .lookupFunction<_SetWindowPosNative, _SetWindowPosDart>(
              'SetWindowPos');
      final monitorFromWindow = user32.lookupFunction<
          _MonitorFromWindowNative, _MonitorFromWindowDart>(
          'MonitorFromWindow');
      final getMonitorInfoW = user32
          .lookupFunction<_GetMonitorInfoWNative, _GetMonitorInfoWDart>(
              'GetMonitorInfoW');

      final rectPtr = calloc<_Rect32>();
      final monitorInfoPtr = calloc<_MonitorInfo>();
      try {
        if (getWindowRect(hwnd, rectPtr) == 0) return false;
        _savedLeft = rectPtr.ref.left;
        _savedTop = rectPtr.ref.top;
        _savedWidth = rectPtr.ref.right - rectPtr.ref.left;
        _savedHeight = rectPtr.ref.bottom - rectPtr.ref.top;
        _savedStyle = getWindowLongPtrW(hwnd, _gwlStyle);

        final monitor =
            monitorFromWindow(hwnd, _monitorDefaultToNearest);
        monitorInfoPtr.ref.cbSize = ffi.sizeOf<_MonitorInfo>();
        if (monitor == ffi.nullptr ||
            getMonitorInfoW(monitor, monitorInfoPtr) == 0) {
          // مقدرناش نحدد حدود الشاشة — ارجع للوضع العادي، ماتعملش تغيير
          // جزئي ناقص.
          _savedStyle = null;
          return false;
        }

        final m = monitorInfoPtr.ref.rcMonitor;
        final newStyle = (_savedStyle! & ~_wsOverlappedWindow) | _wsPopup;
        setWindowLongPtrW(hwnd, _gwlStyle, newStyle);

        final topmost = ffi.Pointer<ffi.Void>.fromAddress(
            0xFFFFFFFFFFFFFFFF); // HWND_TOPMOST == (HWND)-1
        final ok = setWindowPos(
          hwnd,
          topmost,
          m.left,
          m.top,
          m.right - m.left,
          m.bottom - m.top,
          _swpFrameChanged,
        );
        if (ok == 0) {
          // فشل بعد ما غيّرنا الستايل بالفعل — حاول ترجّعه فورًا بدل ما
          // تسيب النافذة بستايل جديد وحجم/مكان قديم (حالة نصّ-متغيّرة سيئة).
          setWindowLongPtrW(hwnd, _gwlStyle, _savedStyle!);
          _savedStyle = null;
          return false;
        }
        return true;
      } finally {
        calloc.free(rectPtr);
        calloc.free(monitorInfoPtr);
      }
    } catch (_) {
      return false;
    }
  }

  /// بيرجّع النافذة لوضعها الأصلي (ستايل، حجم، مكان) وبيشيل الـ topmost.
  /// مفيش فايدة من استدعائها لو [enterKioskMode] ما نجحتش أو اتعادت قبل كده.
  static void exitKioskMode() {
    final user32 = _u32;
    final style = _savedStyle;
    if (user32 == null || style == null) {
      _savedStyle = null;
      return;
    }
    try {
      final hwnd = _findOwnWindow(user32);
      if (hwnd == null) return;

      final setWindowLongPtrW = user32.lookupFunction<
          _SetWindowLongPtrWNative, _SetWindowLongPtrWDart>(
          'SetWindowLongPtrW');
      final setWindowPos = user32
          .lookupFunction<_SetWindowPosNative, _SetWindowPosDart>(
              'SetWindowPos');

      setWindowLongPtrW(hwnd, _gwlStyle, style);
      final notTopmost = ffi.Pointer<ffi.Void>.fromAddress(
          0xFFFFFFFFFFFFFFFE); // HWND_NOTOPMOST == (HWND)-2
      setWindowPos(
        hwnd,
        notTopmost,
        _savedLeft ?? 0,
        _savedTop ?? 0,
        _savedWidth ?? 0,
        _savedHeight ?? 0,
        _swpFrameChanged,
      );
    } catch (_) {
      // أفضل محاولة بس — لو فشلت، النافذة ممكن تفضل بملء الشاشة لحد ما
      // تتقفل يدويًا. مش خطر، مجرد إزعاج (راجع التحذير فوق [enterKioskMode]).
    } finally {
      _savedStyle = null;
      _savedLeft = _savedTop = _savedWidth = _savedHeight = null;
    }
  }

  /// true لو نافذة تطبيقنا هي اللي في المقدمة (عليها التركيز) دلوقتي. false
  /// لو نافذة تانية في المقدمة (يعني المستخدم بدّل لتطبيق/نافذة تانية).
  /// null لو مقدرناش نحدد (user32 مش متاح، أو نافذتنا نفسها مش لاقيينها).
  static bool? isOwnWindowForeground() {
    final user32 = _u32;
    if (user32 == null) return null;
    try {
      final hwnd = _findOwnWindow(user32);
      if (hwnd == null) return null;
      final getForegroundWindow = user32.lookupFunction<
          _GetForegroundWindowNative, _GetForegroundWindowDart>(
          'GetForegroundWindow');
      final foreground = getForegroundWindow();
      // بنقارن .address صراحةً، مش == مباشرة على الـ Pointer نفسه — أضمن
      // ومايعتمدش على تفاصيل تنفيذ Pointer.== في نسخة الـ SDK.
      return foreground.address == hwnd.address;
    } catch (_) {
      return null;
    }
  }

  /// 🚪 [زرار الإغلاق] بيبعت WM_CLOSE لنافذة التطبيق نفسها — نفس اللي Alt+F4
  /// وزرار X العادي بيعملوه بالظبط، فالـ engine بيقفل بشكل نضيف (الـ runner
  /// بيطلع من الـ message loop عند WM_DESTROY). ده أنضف من exit(0) اللي بيقتل
  /// العملية فجأة. بيرجّع true لو الرسالة اتبعتت، false لو مقدرناش.
  static bool requestCloseOwnWindow() {
    final user32 = _u32;
    if (user32 == null) return false;
    try {
      final hwnd = _findOwnWindow(user32);
      if (hwnd == null) return false;
      final postMessage = user32
          .lookupFunction<_PostMessageWNative, _PostMessageWDart>(
              'PostMessageW');
      const wmClose = 0x0010;
      return postMessage(hwnd, wmClose, 0, 0) != 0;
    } catch (_) {
      return false;
    }
  }

  /// PID عمليتنا نفسها. 0 لو مقدرناش نحدد.
  static int currentProcessId() {
    final kernel32 = _k32;
    if (kernel32 == null) return 0;
    try {
      final getPid = kernel32.lookupFunction<_GetCurrentProcessIdNative,
          _GetCurrentProcessIdDart>('GetCurrentProcessId');
      return getPid();
    } catch (_) {
      return 0;
    }
  }

  /// 🔒 [المرحلة 1 - بند 6] PID صاحب اتصال TCP محلي (IPv4 loopback).
  ///
  /// بنقرأ جدول اتصالات TCP (`GetExtendedTcpTable`, TCP_TABLE_OWNER_PID_
  /// CONNECTIONS) وندوّر على صف الطرف "العميل": عنوانه المحلي 127.0.0.1 ومنفذه
  /// المحلي [clientPort] (المنفذ المؤقت اللي العميل بيتصل منه)، ومنفذه البعيد
  /// [serverPort] (منفذ البروكسي عندنا). الصف ده ملك العملية اللي فتحت
  /// الاتصال فعلاً — يعني نعرف مين اللي بيكلّم البروكسي.
  ///
  /// بيرجّع null لو مقدرناش نحدد (API فشل، أو الصف مش موجود). المستدعي لازم
  /// يعتبرها "مش معروف" مش "مرفوض".
  static int? loopbackConnectionOwnerPid({
    required int clientPort,
    required int serverPort,
  }) {
    final lib = _iphlp;
    if (lib == null) return null;
    ffi.Pointer<ffi.Uint8> buf = ffi.nullptr;
    final sizePtr = calloc<ffi.Uint32>();
    try {
      final getTable = lib.lookupFunction<_GetExtendedTcpTableNative,
          _GetExtendedTcpTableDart>('GetExtendedTcpTable');
      const afInet = 2;
      const tcpTableOwnerPidConnections = 4;
      const errorInsufficientBuffer = 122;

      // أول نداء بيرجّع الحجم المطلوب. الجدول ممكن يكبر بين النداءين، فبنعيد
      // لحد 4 مرات بهامش زيادة.
      var rc = getTable(ffi.nullptr, sizePtr, 0, afInet,
          tcpTableOwnerPidConnections, 0);
      for (var attempt = 0;
          attempt < 4 && rc == errorInsufficientBuffer;
          attempt++) {
        if (buf != ffi.nullptr) calloc.free(buf);
        final bytes = sizePtr.value + 4096;
        buf = calloc<ffi.Uint8>(bytes);
        sizePtr.value = bytes;
        rc = getTable(buf.cast<ffi.Void>(), sizePtr, 0, afInet,
            tcpTableOwnerPidConnections, 0);
      }
      if (rc != 0 || buf == ffi.nullptr) return null;

      final totalBytes = sizePtr.value;
      final entries = buf.cast<ffi.Uint32>().value;
      // MIB_TCPROW_OWNER_PID = 6 DWORD: state, localAddr, localPort,
      // remoteAddr, remotePort, owningPid. بعد DWORD العدد.
      if (entries < 0 || 4 + entries * 24 > totalBytes) return null;
      final words =
          buf.cast<ffi.Uint32>().asTypedList(1 + entries * 6);

      int ntohs(int v) => ((v & 0xFF) << 8) | ((v >> 8) & 0xFF);
      const loopbackBe = 0x0100007F; // 127.0.0.1 كـ DWORD (network order)

      for (var i = 0; i < entries; i++) {
        final o = 1 + i * 6;
        if (words[o + 1] == loopbackBe &&
            words[o + 3] == loopbackBe &&
            ntohs(words[o + 2]) == clientPort &&
            ntohs(words[o + 4]) == serverPort) {
          return words[o + 5];
        }
      }
      return null;
    } catch (_) {
      return null;
    } finally {
      if (buf != ffi.nullptr) calloc.free(buf);
      calloc.free(sizePtr);
    }
  }
}
