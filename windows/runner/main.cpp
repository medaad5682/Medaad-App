#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>
#include <d3d11.h>

#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <cwctype>
#include <initializer_list>
#include <string>
#include <vector>

#include "flutter_window.h"
#include "integrity_check.h"
#include "native_checks.h"
#include "process_hardening.h"
#include "structural_checks.h"
#include "utils.h"

namespace {

#ifndef NDEBUG
std::wstring LogPath() {
  wchar_t* appdata = nullptr;
  size_t len = 0;
  _wdupenv_s(&appdata, &len, L"LOCALAPPDATA");
  std::wstring dir = (appdata && len > 0) ? appdata : L".";
  if (appdata) free(appdata);
  dir += L"\\Medaad";
  ::CreateDirectoryW(dir.c_str(), nullptr);
  return dir + L"\\startup.log";
}
#endif

void Log(const char* msg) {
  // 🔒 [إطلاق محدود] لوج الإقلاع بتاع الـ native ما كانش مرتبط إطلاقًا بـ
  // SecurityPolicy.verboseLog بتاع Dart (ده ثابت Dart، والـ native مبيشوفوش)،
  // فكان بيكتب دايمًا في أي نسخة. اتقفل هنا في Release/Profile عن طريق
  // NDEBUG (المعرّف تلقائيًا في الكونفيجين دول حسب CMakeLists.txt) لنفس
  // السبب المكتوب في main.dart: بيكشف تفاصيل داخلية (حالة الحماية، build id،
  // أخطاء غير متوقعة) على ديسك الطالب. لو محتاج نسخة تشخيصية، ابنِها بـ
  // CMAKE_BUILD_TYPE=Debug.
#ifndef NDEBUG
  std::wstring path = LogPath();
  FILE* f = nullptr;
  if (_wfopen_s(&f, path.c_str(), L"a, ccs=UTF-8") != 0 || f == nullptr) return;
  SYSTEMTIME st;
  ::GetLocalTime(&st);
  fwprintf(f, L"%04d-%02d-%02d %02d:%02d:%02d.%03d  [native] %hs\n", st.wYear,
           st.wMonth, st.wDay, st.wHour, st.wMinute, st.wSecond,
           st.wMilliseconds, msg);
  fclose(f);
#endif
}

LONG WINAPI CrashHandler(EXCEPTION_POINTERS* info) {
  char buf[256];
  sprintf_s(buf, "UNHANDLED EXCEPTION code=0x%08lX address=%p",
            info->ExceptionRecord->ExceptionCode,
            info->ExceptionRecord->ExceptionAddress);
  Log(buf);
  return EXCEPTION_EXECUTE_HANDLER;
}


// ---------------------------------------------------------------------------
// Software-rendering (WARP) fallback for old GPUs.
//
// On GPUs that only expose Direct3D 9-class feature levels (e.g. Intel GMA 3100,
// feature level 9_1) the Flutter engine picks the GPU and renders nothing: the
// window shows up fully transparent. The same app renders fine on WARP (the
// Windows software rasterizer).
//
// Windows can be told, per application, to use WARP through plain per-user
// registry values (the same ones the DirectX Control Panel writes; no admin
// rights and no "Graphics Tools" feature needed):
//   HKCU\Software\Microsoft\Direct3D\Application<N>
//       Name         = "<exe file name or full path>"
//       D3DBehaviors = "...;ForceWARP=1;..."
// The setting is read when the process creates its D3D device, so we write it
// and relaunch ourselves once (guarded by an environment variable).
// ---------------------------------------------------------------------------
const wchar_t kD3DKey[] = L"Software\\Microsoft\\Direct3D";
const wchar_t kD3DBehaviors[] =
    L"RequireSDKLayers=0;DredWatson=0;DredAutoBreadcrumbs=0;DredPageFault=0;"
    L"DredBreadcrumbContext=0;FeatureLevelLimit=0;ForceWARP=1;DisableFLUpgrade=0";
const wchar_t kRelaunchEnv[] = L"MEDAAD_WARP_RELAUNCHED";
// Hardware below this feature level is considered unusable for the engine.
const D3D_FEATURE_LEVEL kMinHardwareLevel = D3D_FEATURE_LEVEL_10_0;

bool EqualsNoCase(const std::wstring& a, const std::wstring& b) {
  return _wcsicmp(a.c_str(), b.c_str()) == 0;
}

std::wstring ExeFullPath() {
  std::vector<wchar_t> buf(32768, L'\0');
  const DWORD n =
      ::GetModuleFileNameW(nullptr, buf.data(), static_cast<DWORD>(buf.size()));
  return std::wstring(buf.data(), n);
}

std::wstring ExeDirectory(const std::wstring& full) {
  const size_t p = full.find_last_of(L"\\/");
  return p == std::wstring::npos ? std::wstring(L".") : full.substr(0, p);
}

std::wstring ExeFileNameLower(const std::wstring& full) {
  const size_t p = full.find_last_of(L"\\/");
  std::wstring name = p == std::wstring::npos ? full : full.substr(p + 1);
  std::transform(name.begin(), name.end(), name.begin(),
                 [](wchar_t c) { return static_cast<wchar_t>(std::towlower(c)); });
  return name;
}

std::wstring ReadRegString(HKEY key, const wchar_t* value) {
  DWORD type = 0;
  DWORD bytes = 0;
  if (::RegQueryValueExW(key, value, nullptr, &type, nullptr, &bytes) !=
          ERROR_SUCCESS ||
      type != REG_SZ || bytes == 0) {
    return L"";
  }
  std::vector<wchar_t> buf(bytes / sizeof(wchar_t) + 1, L'\0');
  if (::RegQueryValueExW(key, value, nullptr, &type,
                         reinterpret_cast<LPBYTE>(buf.data()),
                         &bytes) != ERROR_SUCCESS) {
    return L"";
  }
  return std::wstring(buf.data());
}

bool SetRegString(HKEY key, const wchar_t* value, const std::wstring& data) {
  const DWORD bytes =
      static_cast<DWORD>((data.size() + 1) * sizeof(wchar_t));
  return ::RegSetValueExW(key, value, 0, REG_SZ,
                          reinterpret_cast<const BYTE*>(data.c_str()),
                          bytes) == ERROR_SUCCESS;
}

struct D3DAppEntry {
  std::wstring key;   // e.g. "Application3"
  int index = 0;      // e.g. 3
  std::wstring name;  // the "Name" value
};

std::vector<D3DAppEntry> ReadD3DAppEntries() {
  std::vector<D3DAppEntry> out;
  HKEY root = nullptr;
  if (::RegOpenKeyExW(HKEY_CURRENT_USER, kD3DKey, 0, KEY_READ, &root) !=
      ERROR_SUCCESS) {
    return out;
  }
  const std::wstring prefix = L"Application";
  for (DWORD i = 0;; ++i) {
    wchar_t sub[256];
    DWORD len = 256;
    const LONG rc = ::RegEnumKeyExW(root, i, sub, &len, nullptr, nullptr,
                                    nullptr, nullptr);
    if (rc == ERROR_NO_MORE_ITEMS) break;
    if (rc != ERROR_SUCCESS) continue;
    const std::wstring s(sub, len);
    if (s.size() <= prefix.size() || s.compare(0, prefix.size(), prefix) != 0) {
      continue;
    }
    bool digits = true;
    for (size_t k = prefix.size(); k < s.size(); ++k) {
      if (!std::iswdigit(s[k])) digits = false;
    }
    if (!digits) continue;
    D3DAppEntry entry;
    entry.key = s;
    entry.index = _wtoi(s.c_str() + prefix.size());
    HKEY h = nullptr;
    if (::RegOpenKeyExW(root, s.c_str(), 0, KEY_READ, &h) == ERROR_SUCCESS) {
      entry.name = ReadRegString(h, L"Name");
      ::RegCloseKey(h);
    }
    out.push_back(entry);
  }
  ::RegCloseKey(root);
  return out;
}

// Creates (or updates) the per-user "ForceWARP" entry for |name|.
bool WriteWarpEntry(const std::wstring& name) {
  const std::vector<D3DAppEntry> entries = ReadD3DAppEntries();
  std::wstring key_name;
  int max_index = -1;
  for (const D3DAppEntry& e : entries) {
    if (e.index > max_index) max_index = e.index;
    if (key_name.empty() && EqualsNoCase(e.name, name)) key_name = e.key;
  }
  if (key_name.empty()) {
    key_name = L"Application" + std::to_wstring(max_index + 1);
  }
  const std::wstring path = std::wstring(kD3DKey) + L"\\" + key_name;
  HKEY h = nullptr;
  if (::RegCreateKeyExW(HKEY_CURRENT_USER, path.c_str(), 0, nullptr, 0,
                        KEY_WRITE, nullptr, &h, nullptr) != ERROR_SUCCESS) {
    return false;
  }
  const bool ok = SetRegString(h, L"Name", name) &&
                  SetRegString(h, L"D3DBehaviors", kD3DBehaviors);
  ::RegCloseKey(h);
  return ok;
}

// Creates a hardware D3D11 device (allowing feature levels down to 9_1) and
// reports whether it reaches kMinHardwareLevel. If ForceWARP is already active
// for this exe, Windows hands back a WARP device (feature level 11_x) and this
// returns true.
bool HardwareIsUsable(char* detail, size_t detail_size) {
  HMODULE mod = ::LoadLibraryExW(L"d3d11.dll", nullptr,
                                  LOAD_LIBRARY_SEARCH_SYSTEM32);
  if (!mod) {
    sprintf_s(detail, detail_size, "d3d11.dll could not be loaded");
    return false;
  }
  const PFN_D3D11_CREATE_DEVICE create_device =
      reinterpret_cast<PFN_D3D11_CREATE_DEVICE>(
          ::GetProcAddress(mod, "D3D11CreateDevice"));
  if (!create_device) {
    sprintf_s(detail, detail_size, "D3D11CreateDevice not found");
    return false;
  }
  const D3D_FEATURE_LEVEL levels[] = {
      D3D_FEATURE_LEVEL_11_0, D3D_FEATURE_LEVEL_10_1, D3D_FEATURE_LEVEL_10_0,
      D3D_FEATURE_LEVEL_9_3,  D3D_FEATURE_LEVEL_9_2,  D3D_FEATURE_LEVEL_9_1};
  ID3D11Device* device = nullptr;
  D3D_FEATURE_LEVEL got = D3D_FEATURE_LEVEL_9_1;
  const HRESULT hr = create_device(
      nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr, 0, levels,
      static_cast<UINT>(ARRAYSIZE(levels)), D3D11_SDK_VERSION, &device, &got,
      nullptr);
  if (device) device->Release();
  if (FAILED(hr)) {
    sprintf_s(detail, detail_size, "hardware D3D11 device failed hr=0x%08lX",
              static_cast<unsigned long>(hr));
    return false;
  }
  sprintf_s(detail, detail_size, "hardware D3D11 feature level=0x%04X (min 0x%04X)",
            static_cast<unsigned int>(got),
            static_cast<unsigned int>(kMinHardwareLevel));
  return got >= kMinHardwareLevel;
}

bool EnvVarIsSet(const wchar_t* name) {
  return ::GetEnvironmentVariableW(name, nullptr, 0) > 0;
}

bool RelaunchSelf() {
  ::SetEnvironmentVariableW(kRelaunchEnv, L"1");  // inherited by the child
  const std::wstring exe = ExeFullPath();
  const std::wstring dir = ExeDirectory(exe);
  const std::wstring cmd_line = ::GetCommandLineW();
  std::vector<wchar_t> cmd(cmd_line.begin(), cmd_line.end());
  cmd.push_back(L'\0');
  STARTUPINFOW si;
  ZeroMemory(&si, sizeof(si));
  si.cb = sizeof(si);
  PROCESS_INFORMATION pi;
  ZeroMemory(&pi, sizeof(pi));
  if (!::CreateProcessW(exe.c_str(), cmd.data(), nullptr, nullptr, FALSE, 0,
                        nullptr, dir.c_str(), &si, &pi)) {
    return false;
  }
  ::CloseHandle(pi.hThread);
  ::CloseHandle(pi.hProcess);
  return true;
}

void ShowUnsupportedGpuMessage() {
  // Arabic first (the app's audience), English second.
  ::MessageBoxW(
      nullptr,
      L"\u0647\u0630\u0627 \u0627\u0644\u062C\u0647\u0627\u0632 \u0644\u0627 "
      L"\u064A\u062F\u0639\u0645 \u0645\u062A\u0637\u0644\u0628\u0627\u062A "
      L"\u0627\u0644\u0631\u0633\u0645 \u0627\u0644\u0644\u0627\u0632\u0645\u0629 "
      L"\u0644\u062A\u0634\u063A\u064A\u0644 \u0627\u0644\u062A\u0637\u0628\u064A\u0642 "
      L"(Direct3D 11).\n"
      L"\u062C\u0631\u0651\u0628 \u062A\u0634\u063A\u064A\u0644 "
      L"\u0627\u0644\u062A\u0637\u0628\u064A\u0642 \u0639\u0644\u0649 "
      L"\u062C\u0647\u0627\u0632 \u0622\u062E\u0631\u060C \u0623\u0648 "
      L"\u062D\u062F\u0651\u062B \u062A\u0639\u0631\u064A\u0641 "
      L"\u0643\u0631\u062A \u0627\u0644\u0634\u0627\u0634\u0629.\n\n"
      L"This device does not meet the graphics requirements (Direct3D 11). "
      L"Try another device or update the graphics driver.",
      L"Medaad", MB_OK | MB_ICONERROR | MB_RTLREADING | MB_RIGHT);
}

// Returns true if this process must exit right away (either because it has
// relaunched itself with WARP forced, or because the device is unsupported).
bool EnsureUsableGraphics(int* exit_code) {
  *exit_code = EXIT_SUCCESS;
  const bool already_relaunched = EnvVarIsSet(kRelaunchEnv);

  char detail[160];
  const bool usable = HardwareIsUsable(detail, sizeof(detail));
  Log(detail);
  if (usable) return false;  // normal path: GPU is fine (or WARP already forced)

  if (already_relaunched) {
    Log("GPU is unusable and ForceWARP did not take effect after relaunch");
    ShowUnsupportedGpuMessage();
    *exit_code = EXIT_FAILURE;
    return true;
  }

  const std::wstring exe = ExeFullPath();
  const bool wrote_name = WriteWarpEntry(ExeFileNameLower(exe));
  const bool wrote_path = WriteWarpEntry(exe);
  Log(wrote_name && wrote_path ? "ForceWARP registry entries written"
                               : "ForceWARP registry write had errors");
  if (!wrote_name && !wrote_path) {
    ShowUnsupportedGpuMessage();
    *exit_code = EXIT_FAILURE;
    return true;
  }
  if (!RelaunchSelf()) {
    Log("relaunch FAILED");
    ShowUnsupportedGpuMessage();
    *exit_code = EXIT_FAILURE;
    return true;
  }
  Log("relaunching with ForceWARP (software rendering)");
  return true;
}

// 🔒 DLLs النظام المؤجّلة بتتحمّل من System32 بس، فأي نسخة بنفس الاسم جنب
// الـ exe بتتجاهل. لازم قبل أول استخدام ليها (فحص السلامة بيستخدم bcrypt).
void PreloadSystemDlls() {
  for (const wchar_t* name : {L"bcrypt.dll", L"dwmapi.dll", L"wintrust.dll"}) {
    ::LoadLibraryExW(name, nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
  }
}

// 🔒 [نسخة واحدة بس] نسختين من التطبيق بيفتحوا نفس صناديق Hive وبيتخانقوا على
// ملف الـ .lock (ERROR_LOCK_VIOLATION). الـ mutex بيتاخد بعد EnsureUsableGraphics
// (عشان الـ relaunch بـ WARP ما يتعارضش مع نفسه). لو نسخة تانية شغالة: نرجّع
// نافذتها للمقدمة ونخرج. لو العملية القديمة لسه بتقفل (من غير نافذة) بنستناها
// لحد ~5 ثواني قبل ما نستسلم.
constexpr wchar_t kWindowClassNameForActivate[] = L"MedaadWindowsAppWindow";

bool ActivateExistingWindow() {
  HWND hwnd = ::FindWindowW(kWindowClassNameForActivate, nullptr);
  if (!hwnd) return false;
  if (::IsIconic(hwnd)) ::ShowWindow(hwnd, SW_RESTORE);
  ::SetForegroundWindow(hwnd);
  return true;
}

// true = نكمّل تشغيل عادي (احنا النسخة الوحيدة، أو الـ mutex مش متاح).
// false = نسخة تانية شغالة، لازم نخرج.
bool AcquireSingleInstance() {
  HANDLE mutex = ::CreateMutexW(nullptr, FALSE, L"Local\\MedaadWindowsApp.SingleInstance");
  if (!mutex) return true;  // مش هنمنع التشغيل بسبب فشل الـ mutex نفسه
  // الـ handle عمدًا مش بيتقفل: بيفضل ماسك لحد ما العملية تخلص.
  if (::WaitForSingleObject(mutex, 0) != WAIT_TIMEOUT) return true;  // احنا الأولانيين
  for (int i = 0; i < 20; ++i) {  // 20 x 250ms = 5s
    if (ActivateExistingWindow()) return false;
    const DWORD w = ::WaitForSingleObject(mutex, 250);
    if (w == WAIT_OBJECT_0 || w == WAIT_ABANDONED) return true;  // القديمة خلصت
  }
  ActivateExistingWindow();
  return false;
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  ::SetUnhandledExceptionFilter(CrashHandler);
  PreloadSystemDlls();

  // 🔒 [تطوير ١] أول حاجة تمامًا، قبل أي حاجة تانية حتى الـlog الأول: بيسجّل
  // LdrRegisterDllNotification عشان يغطي أي موديول يتحمّل من أول لحظة ممكنة
  // في حياة العملية (بما فيها نافذة الحقن بتاعة `frida -f` اللي بتخلص قبل ما
  // أي كود تاني بتاعنا يتنفذ أصلًا). القايمة فاضية دلوقتي عمدًا (Dart لسه ما
  // بدأش)؛ Dart بيكمّلها بعدين بقايمة TamperGuard الكاملة عن طريق
  // updateDllMonitorMarkers (راجع app_secret_channel.cpp) من غير ما يصفّر
  // اللي اتسجّل قبل كده.
  RegisterDllLoadMonitor({});

  // 🔒 [allowlist] اقرا العملية الأب وخزّنها فورًا (الأب ممكن يخلص بعد كده).
  PrimeParentProcessInfo();

  Log("=== startup begin ===");
  Log("dll load monitor registered (pre-markers)");
  {
    char cfg[400];
    sprintf_s(cfg,
              "build config: integrity_enforce=%d pubkey_len=%d harden(dll=%d img=%d ext=%d dacl=%d acg=%d)",
              INTEGRITY_ENFORCE, static_cast<int>(sizeof(INTEGRITY_PUBKEY_HEX)) - 1,
              HARDEN_DLL_DIRS, HARDEN_IMAGE_LOAD, HARDEN_EXTENSION_POINTS,
              HARDEN_PROCESS_DACL, HARDEN_DYNAMIC_CODE);
    Log(cfg);
  }

  // 🔒 منع تسريب مفاتيح جلسات TLS: بعض مكتبات TLS (GnuTLS وغيرها) بتكتب مفاتيح
  // الجلسة في الملف اللي بيشاور عليه SSLKEYLOGFILE، وده بيخلّي Wireshark يفك
  // تشفير وصلة الفيديو المحلية. بنمسحه من بيئة العملية قبل ما أي مكتبة تقراه.
  ::SetEnvironmentVariableW(L"SSLKEYLOGFILE", nullptr);
  _putenv("SSLKEYLOGFILE=");

  // 🔒 [المرحلة 2 - بند 8] تحصين العملية — لازم يبقى أول حاجة، قبل أي تحميل DLL
  // بالاسم وقبل الـ engine. كل إعداد ليه مفتاح تفعيل (راجع process_hardening.h)،
  // وأي فشل بيتسجّل بس ومبيوقفش التشغيل.
  {
    const std::string hardening = ApplyProcessHardening();
    const std::string line = "hardening: " + hardening;
    Log(line.c_str());
  }

  // 🔒 [المرحلة 1 - بند 1] فحص سلامة الملفات قبل ما أي كود Dart/engine يشتغل.
  // INTEGRITY_ENFORCE=0 (الافتراضي): بنسجّل النتيجة بس، والتطبيق بيكمّل، وDart
  // بيبلّغ عنها للسيرفر (getIntegrityStatus). =1: الفحص الفاشل بيقفل التطبيق.
  {
    const IntegrityResult integrity = VerifyAppIntegrity(ExeDirectory(ExeFullPath()));
    char msg[320];
    sprintf_s(msg, "integrity: status=%d reason=%s detail=%s enforce=%d",
              static_cast<int>(integrity.status), integrity.reason.c_str(),
              integrity.detail.c_str(), INTEGRITY_ENFORCE);
    Log(msg);
#if INTEGRITY_ENFORCE
    if (integrity.status == IntegrityResult::Status::kFailed) {
      // رسالة عامة عمدًا (مفيش تفاصيل بتفضح آلية الفحص). الكود 0xE2A1 ليك إنت.
      ::MessageBoxW(
          nullptr,
          L"\u062A\u0639\u0630\u0651\u0631 \u062A\u0634\u063A\u064A\u0644 "
          L"\u0627\u0644\u062A\u0637\u0628\u064A\u0642. \u0623\u0639\u062F "
          L"\u062A\u062D\u0645\u064A\u0644\u0647 \u0645\u0646 "
          L"\u0627\u0644\u0645\u0635\u062F\u0631 \u0627\u0644\u0631\u0633\u0645\u064A.\n"
          L"Unable to start the app. Please re-download it from the official source.\n"
          L"(0xE2A1)",
          L"Medaad", MB_OK | MB_ICONERROR | MB_RTLREADING | MB_RIGHT);
      return EXIT_FAILURE;
    }
#endif
  }

  // 🔒 [سياسة الثقة] بعد ما الـ integrity اتحقق منه (توقيع المانيفست + hash كل ملف
  // + مفيش ملف زيادة): قايمة المانيفست بتبقى هي الـ allowlist الوحيد لملفات مجلد
  // التطبيق في فحوصات "DLL غير موثوق". لو مفيش مانيفست متحقق منه (بناء محلي أو
  // فحص فاشل مع INTEGRITY_ENFORCE=0) بنرجع للسلوك القديم (المجلد كله موثوق).
  {
    std::vector<std::wstring> verified;
    const bool have_manifest = GetVerifiedBinaryList(&verified);
    ConfigureAppDirTrust(have_manifest, verified);
    Log(have_manifest ? "app-dir trust: STRICT (signed-manifest allowlist)"
                      : "app-dir trust: legacy (no verified manifest)");
  }

  // 🔒 [تقوية فحص الـ hooks] مراقب مستمر للدوال الحرجة (latch دايم). بنشغّله هنا
  // (بعد تحصين العملية والـ integrity، وقبل الـ engine وأي كود Dart).
  StartHookWatchdog();
  Log("hook watchdog started");

  // 🔒 [الفحوصات البنيوية] thread المراقبة (ذاكرة غير مربوطة بملف، PE في ذاكرة مش
  // image، hooks على كل exports، سلامة .text) — راجع structural_checks.h.
  {
    const std::string build_line = "build id: " + BuildIdString();
    Log(build_line.c_str());
  }
  StartStructuralWatchdog();
  Log("structural watchdog started");

  int early_exit_code = EXIT_SUCCESS;
  if (EnsureUsableGraphics(&early_exit_code)) {
    Log("exiting early (graphics fallback)");
    return early_exit_code;
  }

  if (!AcquireSingleInstance()) {
    Log("another instance is running: activated its window, exiting");
    return EXIT_SUCCESS;
  }

  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }
  Log("console attach step done");

  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  Log("CoInitializeEx done");

  flutter::DartProject project(L"data");
  Log("DartProject created");

  std::vector<std::string> command_line_arguments = GetCommandLineArguments();
  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));
  Log("dart entrypoint args set");

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"Medaad", origin, size)) {
    Log("window.Create FAILED");
    return EXIT_FAILURE;
  }
  Log("window.Create ok");
  window.SetQuitOnClose(true);

  Log("entering message loop");
  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }
  Log("message loop exited");

  ::CoUninitialize();
  Log("=== exit ===");
  return EXIT_SUCCESS;
}
