#include "native_checks.h"
#include "structural_checks.h"

#include <windows.h>
#include <bcrypt.h>
#include <psapi.h>
#include <tlhelp32.h>
#include <winioctl.h>
#include <winternl.h>
#include <softpub.h>
#include <wintrust.h>

#include <algorithm>
#include <array>
#include <atomic>
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <cwchar>
#include <cwctype>
#include <map>
#include <mutex>
#include <set>
#include <string>
#include <vector>

#include <winver.h>

#ifdef _MSC_VER
#pragma comment(lib, "wintrust.lib")
// 🔒 GetFileVersionInfo*/VerQueryValue (اسم شركة صاحب الـ hook — DescribeAddressOwner)
#pragma comment(lib, "version.lib")
#endif

#if defined(_M_X64) || defined(_M_IX86) || defined(__x86_64__) || defined(__i386__)
#include <intrin.h>
#define MEDAAD_HAS_CPUID 1
#endif

#ifndef RRF_SUBKEY_WOW64_64KEY
#define RRF_SUBKEY_WOW64_64KEY 0x00010000
#endif

namespace {

// ---------------------------------------------------------------------------
// أدوات نصوص
// ---------------------------------------------------------------------------
std::string Narrow(const std::wstring& w) {
  if (w.empty()) return "";
  const int n = ::WideCharToMultiByte(CP_UTF8, 0, w.data(),
                                      static_cast<int>(w.size()), nullptr, 0,
                                      nullptr, nullptr);
  if (n <= 0) return "";
  std::string s(static_cast<size_t>(n), '\0');
  ::WideCharToMultiByte(CP_UTF8, 0, w.data(), static_cast<int>(w.size()), &s[0],
                        n, nullptr, nullptr);
  return s;
}

std::wstring LowerW(std::wstring s) {
  std::transform(s.begin(), s.end(), s.begin(), [](wchar_t c) {
    return static_cast<wchar_t>(std::towlower(c));
  });
  return s;
}

std::string LowerA(std::string s) {
  std::transform(s.begin(), s.end(), s.begin(), [](unsigned char c) {
    return static_cast<char>(std::tolower(c));
  });
  return s;
}

std::wstring Widen(const std::string& s) {
  if (s.empty()) return L"";
  const int n = ::MultiByteToWideChar(CP_UTF8, 0, s.data(),
                                      static_cast<int>(s.size()), nullptr, 0);
  if (n <= 0) return L"";
  std::wstring w(static_cast<size_t>(n), L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), &w[0],
                        n);
  return w;
}

std::wstring BaseName(const std::wstring& path) {
  const size_t p = path.find_last_of(L"\\/");
  return p == std::wstring::npos ? path : path.substr(p + 1);
}

// ---------------------------------------------------------------------------
// Debugger
// ---------------------------------------------------------------------------
typedef LONG(NTAPI* NtQueryInformationProcessFn)(HANDLE, ULONG, PVOID, ULONG,
                                                 PULONG);

NtQueryInformationProcessFn GetNtQip() {
  HMODULE nt = ::GetModuleHandleW(L"ntdll.dll");
  if (!nt) return nullptr;
  return reinterpret_cast<NtQueryInformationProcessFn>(
      ::GetProcAddress(nt, "NtQueryInformationProcess"));
}

// بيرجّع اسم الإشارة اللي اتلقت، أو "" لو مفيش debugger.
std::string DetectDebugger() {
  // 1) قراءة BeingDebugged مباشرة من الـ PEB (من غير أي API ممكن يتعمله hook).
  PEB* peb = reinterpret_cast<PEB*>(NtCurrentTeb()->ProcessEnvironmentBlock);
  if (peb && peb->BeingDebugged) return "peb";

  // 2) IsDebuggerPresent
  if (::IsDebuggerPresent()) return "present";

  // 3) CheckRemoteDebuggerPresent
  BOOL remote = FALSE;
  if (::CheckRemoteDebuggerPresent(::GetCurrentProcess(), &remote) && remote) {
    return "remote";
  }

  // 4–6) NtQueryInformationProcess: DebugPort / DebugObjectHandle / DebugFlags.
  const auto qip = GetNtQip();
  if (qip) {
    const HANDLE self = ::GetCurrentProcess();

    ULONG_PTR port = 0;
    if (qip(self, 7 /*ProcessDebugPort*/, &port, sizeof(port), nullptr) == 0 &&
        port != 0) {
      return "port";
    }

    HANDLE object = nullptr;
    // STATUS_SUCCESS = في debug object متربط. STATUS_PORT_NOT_SET = مفيش.
    if (qip(self, 0x1E /*ProcessDebugObjectHandle*/, &object, sizeof(object),
            nullptr) == 0 &&
        object != nullptr) {
      return "object";
    }

    ULONG flags = 1;
    // ProcessDebugFlags بترجّع 0 لما العملية متdebug (NoDebugInherit = 0).
    if (qip(self, 0x1F /*ProcessDebugFlags*/, &flags, sizeof(flags), nullptr) ==
            0 &&
        flags == 0) {
      return "flags";
    }
  }
  return "";
}

// ---------------------------------------------------------------------------
// الموديولات المحمّلة: PEB → Ldr → InMemoryOrderModuleList (من غير أي handle).
// ---------------------------------------------------------------------------
struct LoadedModule {
  std::wstring path;  // المسار الكامل (ممكن يكون فاضي)
  std::wstring name;  // الاسم فقط
  UINT_PTR base = 0;  // DllBase (من PEB)، فاضي = 0 لو مقدرناش نقرأه
};

std::vector<LoadedModule> ListModules() {
  std::vector<LoadedModule> out;
  PEB* peb = reinterpret_cast<PEB*>(NtCurrentTeb()->ProcessEnvironmentBlock);
  if (!peb || !peb->Ldr) return out;

  LIST_ENTRY* head = &peb->Ldr->InMemoryOrderModuleList;
  LIST_ENTRY* cur = head->Flink;
  // سقف أمان ضد قايمة تالفة/محوّرة (حلقة لا نهائية).
  for (int guard = 0; cur && cur != head && guard < 4096; ++guard) {
    LDR_DATA_TABLE_ENTRY* entry =
        CONTAINING_RECORD(cur, LDR_DATA_TABLE_ENTRY, InMemoryOrderLinks);
    LoadedModule m;
    if (entry->FullDllName.Buffer && entry->FullDllName.Length > 0) {
      m.path.assign(entry->FullDllName.Buffer,
                    entry->FullDllName.Length / sizeof(wchar_t));
      m.name = BaseName(m.path);
    }
    m.base = reinterpret_cast<UINT_PTR>(entry->DllBase);
    out.push_back(std::move(m));
    cur = cur->Flink;
  }
  return out;
}

// ---------------------------------------------------------------------------
// 🔒 [إضافة] كشف threads شغّالة عندنا بعنوان بداية (Win32 start address) برّه
// نطاق أي موديول محمّل معروف — إشارة مستقلة تمامًا عن ListModules() نفسها،
// فبتغطي بالظبط الحالة اللي الـموديول نفسه مش هيظهر فيها أصلًا (manual
// mapping بدل LoadLibrary). عكس فحص RWX الموجود (نمو عن baseline)، الفحص ده
// مش حساس لتوقيت أول قراءة: أي thread "غريب" بيتلقط في أي لحظة نشتغل فيها،
// حتى لو اتعمل حقن قبل أول فحص.
// ---------------------------------------------------------------------------
struct ModuleRange {
  UINT_PTR base;
  UINT_PTR end;  // base + SizeOfImage
};

std::vector<ModuleRange> BuildModuleRanges(
    const std::vector<LoadedModule>& modules) {
  std::vector<ModuleRange> ranges;
  ranges.reserve(modules.size());
  for (const LoadedModule& m : modules) {
    if (m.base == 0) continue;
    MODULEINFO info;
    if (::K32GetModuleInformation(::GetCurrentProcess(),
                                   reinterpret_cast<HMODULE>(m.base), &info,
                                   sizeof(info))) {
      ranges.push_back({m.base, m.base + info.SizeOfImage});
    } else {
      // فشلنا نقرأ الحجم: نفترض صفحة واحدة بدل ما نتجاهل الموديول تمامًا
      // (أحسن من نطاق فاضي يخلّي كل حاجة "غريبة").
      ranges.push_back({m.base, m.base + 0x1000});
    }
  }
  return ranges;
}

bool AddressInAnyModule(UINT_PTR addr, const std::vector<ModuleRange>& ranges) {
  for (const ModuleRange& r : ranges) {
    if (addr >= r.base && addr < r.end) return true;
  }
  return false;
}

// NtQueryInformationThread، ThreadQuerySetWin32StartAddress = 9 (موثّق عمومًا
// رغم إنه مش جزء من winternl.h الرسمي).
typedef LONG(NTAPI* NtQueryInformationThreadFn)(HANDLE, ULONG, PVOID, ULONG,
                                                PULONG);

NtQueryInformationThreadFn GetNtQit() {
  HMODULE nt = ::GetModuleHandleW(L"ntdll.dll");
  if (!nt) return nullptr;
  return reinterpret_cast<NtQueryInformationThreadFn>(
      ::GetProcAddress(nt, "NtQueryInformationThread"));
}

std::wstring AppDirLower() {
  std::vector<wchar_t> buf(32768, L'\0');
  const DWORD n =
      ::GetModuleFileNameW(nullptr, buf.data(), static_cast<DWORD>(buf.size()));
  std::wstring full(buf.data(), n);
  const size_t p = full.find_last_of(L"\\/");
  if (p == std::wstring::npos) return L"";
  return LowerW(full.substr(0, p + 1));
}

std::wstring WindowsDirLower() {
  wchar_t buf[MAX_PATH] = {};
  const UINT n = ::GetWindowsDirectoryW(buf, MAX_PATH);
  if (n == 0 || n >= MAX_PATH) return L"c:\\windows\\";
  std::wstring dir = LowerW(std::wstring(buf, n));
  if (dir.empty() || dir.back() != L'\\') dir += L'\\';
  return dir;
}

bool StartsWith(const std::wstring& s, const std::wstring& prefix) {
  return !prefix.empty() && s.size() >= prefix.size() &&
         s.compare(0, prefix.size(), prefix) == 0;
}

// 🔒 [سياسة الثقة] مجلد ويندوز مش كله موثوق: فيه مجلدات فرعية المستخدم العادي
// (من غير صلاحيات أدمن) بيقدر يكتب فيها، فأي DLL بيتحط هناك كان بياخد "موثوق"
// تلقائي بس عشان مساره بيبدأ بـ C:\Windows\. القايمة دي من المعروف عمومًا عن
// الصلاحيات الافتراضية لويندوز (مش اتجرّبت على جهازك) — راجعها لو ظهر false
// positive لـ DLL شرعي محمّل من واحد منها.
// [lpath] و[win_dir] lowercase، و[win_dir] بينتهي بـ "\\".
bool IsInTrustedWindowsDir(const std::wstring& lpath,
                           const std::wstring& win_dir) {
  if (!StartsWith(lpath, win_dir)) return false;
  static const wchar_t* const kUserWritable[] = {
      L"temp\\",
      L"tasks\\",
      L"tracing\\",
      L"registration\\crmlog\\",
      L"system32\\tasks\\",
      L"system32\\com\\dmp\\",
      L"system32\\spool\\drivers\\color\\",
      L"syswow64\\tasks\\",
      L"syswow64\\com\\dmp\\",
  };
  const size_t base = win_dir.size();  // <= lpath.size() (StartsWith فوق)
  for (const wchar_t* sub : kUserWritable) {
    if (lpath.compare(base, std::wcslen(sub), sub) == 0) return false;
  }
  return true;
}

// ---------------------------------------------------------------------------
// 🔒 [المرحلة 2 - ١] توقيع الموديول (Authenticode) بدل الاعتماد على الأسماء بس.
// DLL خارج مجلد التطبيق وويندوز بيتعتبر موثوق لو توقيعه المضمّن صالح (مضادات
// الفيروسات، تعريفات الصوت، امتدادات OneDrive/7-Zip... كلها موقّعة). غير الموقّع
// فقط هو اللي بيفضل "غير موثوق". الفحص من غير أي اتصال شبكة (CACHE_ONLY، من غير
// فحص إلغاء) والنتيجة بتتخزّن بمفتاح (مسار + حجم + وقت تعديل) فمفيش تكلفة بعد
// أول مرة، وتبديل الملف على نفس المسار بيبطل الكاش.
// ---------------------------------------------------------------------------
#ifndef WTD_CACHE_ONLY_URL_RETRIEVAL
#define WTD_CACHE_ONLY_URL_RETRIEVAL 0x00001000
#endif
#ifndef WTD_REVOCATION_CHECK_NONE
#define WTD_REVOCATION_CHECK_NONE 0x00000010
#endif

bool FileStamp(const std::wstring& path, ULONGLONG* size, ULONGLONG* mtime) {
  WIN32_FILE_ATTRIBUTE_DATA fa;
  if (!::GetFileAttributesExW(path.c_str(), GetFileExInfoStandard, &fa)) {
    return false;
  }
  *size = (static_cast<ULONGLONG>(fa.nFileSizeHigh) << 32) | fa.nFileSizeLow;
  *mtime = (static_cast<ULONGLONG>(fa.ftLastWriteTime.dwHighDateTime) << 32) |
           fa.ftLastWriteTime.dwLowDateTime;
  return true;
}

bool VerifyEmbeddedSignature(const std::wstring& path) {
  WINTRUST_FILE_INFO file_info;
  ZeroMemory(&file_info, sizeof(file_info));
  file_info.cbStruct = sizeof(file_info);
  file_info.pcwszFilePath = path.c_str();

  WINTRUST_DATA data;
  ZeroMemory(&data, sizeof(data));
  data.cbStruct = sizeof(data);
  data.dwUIChoice = WTD_UI_NONE;
  data.fdwRevocationChecks = WTD_REVOKE_NONE;
  data.dwUnionChoice = WTD_CHOICE_FILE;
  data.pFile = &file_info;
  data.dwStateAction = WTD_STATEACTION_VERIFY;
  data.dwProvFlags = WTD_CACHE_ONLY_URL_RETRIEVAL | WTD_REVOCATION_CHECK_NONE;

  GUID action = WINTRUST_ACTION_GENERIC_VERIFY_V2;
  HWND no_ui = static_cast<HWND>(INVALID_HANDLE_VALUE);
  const LONG status = ::WinVerifyTrust(no_ui, &action, &data);
  data.dwStateAction = WTD_STATEACTION_CLOSE;
  ::WinVerifyTrust(no_ui, &action, &data);
  return status == ERROR_SUCCESS;
}

struct SigCacheEntry {
  ULONGLONG size;
  ULONGLONG mtime;
  bool signed_ok;
};

// true = الملف موقّع توقيع صالح. أي فشل في تحديد حالة الملف = false (يعني غير
// موقّع، فيفضل تحت فحص "غير موثوق" زي الأول — مش بنوسّع الثقة عند الشك).
bool IsModuleSigned(const std::wstring& path) {
  static std::map<std::wstring, SigCacheEntry> cache;
  ULONGLONG size = 0, mtime = 0;
  if (!FileStamp(path, &size, &mtime)) return false;
  const std::wstring key = LowerW(path);
  const auto it = cache.find(key);
  if (it != cache.end() && it->second.size == size && it->second.mtime == mtime) {
    return it->second.signed_ok;
  }
  const bool ok = VerifyEmbeddedSignature(path);
  cache[key] = SigCacheEntry{size, mtime, ok};
  return ok;
}

// ---------------------------------------------------------------------------
// 🔒 [المرحلة 2 - ٢] كشف الـ hooks: بنقارن أول 16 بايت من دالة حساسة في الذاكرة
// بنفس البايتات في ملف الـ DLL على القرص (بتتقرا مرة واحدة وتتخزّن). لو اختلفت:
//  • قفزة (jmp/call) لعنوان جوّه موديول نظام = تعديل شرعي من الـ loader
//    (import optimization / retpoline) فمش hook.
//  • أي حاجة تانية (قفزة لعنوان برّه موديولات النظام، xor eax,eax;ret، int3...)
//    = hook/patch.
// وكمان لو عنوان الدالة نفسه (EAT) بقى برّه موديولات النظام = "eat:<func>".
// ⚠️ مضادات فيروسات/EDR بتحط hooks جوّه كل العمليات، فالـ policy بتبدأ "تقارير
// فقط" (apiHookEnforced=false) لحد ما تشوف نسبة الـ false positives.
// ---------------------------------------------------------------------------
#if defined(_M_X64) || defined(__x86_64__)
constexpr DWORD kProbe = 16;

// 🔒 [توسعة فحص الـ hooks] كل دالة ليها "درجة":
//  • kCritical: دوال بتتخذ عليها قرارات أمنية فعلية في التطبيق (debugger / منع
//    التصوير / التوقيعات والـ hash / بصمة الجهاز / جلسة RDP / عدّ الموديولات...).
//    مضادات الفيروسات وEDR مالهاش سبب تعمل hook عليها، فأي اختلاف = إشارة قوية
//    وبتتغذّى على نفس مسار api_hook القديم (hook_signal).
//  • kEdrProne: دوال ذاكرة/عمليات/ملفات/registry/تحميل DLLs — الـ AV وEDR (وأدوات
//    زي Sandboxie) بتعمل عليها hooks شرعية جوّه كل العمليات. بنسجّلها للتشخيص
//    بس (hook_info) ومش بتتحجب عليها، عشان ما نظلمش طالب عنده مضاد فيروسات.
enum class HookTier { kCritical, kEdrProne };

struct HookTarget {
  const wchar_t* module;
  const char* func;
  HookTier tier;
};

bool AddressInSystemModule(const void* addr) {
  HMODULE owner = nullptr;
  if (!::GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS |
                                GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                            reinterpret_cast<LPCWSTR>(addr), &owner) ||
      !owner) {
    return false;
  }
  wchar_t buf[MAX_PATH * 2];
  const DWORD n = ::GetModuleFileNameW(owner, buf, ARRAYSIZE(buf));
  if (n == 0 || n >= ARRAYSIZE(buf)) return false;
  static const std::wstring win_dir = WindowsDirLower();
  return IsInTrustedWindowsDir(LowerW(std::wstring(buf, n)), win_dir);
}

// ---------------------------------------------------------------------------
// 🔒 [نسب الـ hook لصاحبه] لما نلاقي hook، بنحدّد *مين* صاحب كود التحويلة (الموديول
// اللي القفزة رايحة له): اسم الملف + اسم الشركة من Version Info بتاع الملف نفسه
// (مش جدول أسماء من عندنا). ده اللي بيفرّق مضاد فيروسات/EDR (false positive) عن
// أداة حقن: الأولى بتشاور على DLL بتاعها، والتانية غالبًا على "private-memory".
// ⚠️ اسم الملف بس (من غير مسار — الملف ممكن يكون تحت مجلد المستخدم).
// ---------------------------------------------------------------------------
// بيشيل الفواصل والأقواس والـ| والمحارف التحكّمية (الإشارة بتتقسّم عليها) ويقصّ.
std::string CleanTag(const std::string& in, size_t max_len) {
  std::string out;
  for (const char ch : in) {
    const unsigned char u = static_cast<unsigned char>(ch);
    if (u < 0x20 || ch == ',' || ch == ';' || ch == '|' || ch == '(' ||
        ch == ')' || ch == '[' || ch == ']') {
      continue;
    }
    out += ch;
    if (out.size() >= max_len) break;
  }
  return out;
}

std::wstring Hex4(WORD v) {
  static const wchar_t kDigits[] = L"0123456789abcdef";
  std::wstring s(4, L'0');
  for (size_t i = 4; i > 0; --i) {
    s[i - 1] = kDigits[v & 0xF];
    v = static_cast<WORD>(v >> 4);
  }
  return s;
}

bool QueryVerString(const BYTE* data, const std::wstring& base,
                    const wchar_t* field, std::string* out) {
  const std::wstring sub = base + field;
  LPVOID val = nullptr;
  UINT len = 0;
  if (!::VerQueryValueW(data, sub.c_str(), &val, &len) || !val || len == 0) {
    return false;
  }
  const wchar_t* w = static_cast<const wchar_t*>(val);
  std::wstring text;
  for (UINT i = 0; i < len && w[i] != L'\0'; ++i) text += w[i];
  *out = Narrow(text);
  return !out->empty();
}

// اسم الشركة (CompanyName، وإلا ProductName، وإلا FileDescription) من Version
// Info. بيتخزّن في كاش لكل مسار عشان ما نقراش القرص كل فحص (المراقب ~كل 200ms).
std::string ModuleVendor(const std::wstring& path) {
  static std::mutex mu;
  static std::map<std::wstring, std::string> cache;
  const std::wstring key = LowerW(path);
  {
    std::lock_guard<std::mutex> lk(mu);
    const auto it = cache.find(key);
    if (it != cache.end()) return it->second;
  }
  std::string vendor;
  DWORD ignored = 0;
  const DWORD size = ::GetFileVersionInfoSizeW(path.c_str(), &ignored);
  if (size > 0 && size < (1u << 20)) {
    std::vector<BYTE> data(size);
    if (::GetFileVersionInfoW(path.c_str(), 0, size, data.data())) {
      struct LangCodePage {
        WORD lang;
        WORD codepage;
      };
      std::vector<std::wstring> bases;
      LangCodePage* tr = nullptr;
      UINT tr_len = 0;
      if (::VerQueryValueW(data.data(), L"\\VarFileInfo\\Translation",
                           reinterpret_cast<LPVOID*>(&tr), &tr_len) &&
          tr && tr_len >= sizeof(LangCodePage)) {
        bases.push_back(L"\\StringFileInfo\\" + Hex4(tr[0].lang) +
                        Hex4(tr[0].codepage) + L"\\");
      }
      bases.push_back(L"\\StringFileInfo\\040904b0\\");  // en-US Unicode
      bases.push_back(L"\\StringFileInfo\\040904e4\\");  // en-US Latin-1
      static const wchar_t* const kFields[] = {L"CompanyName", L"ProductName",
                                               L"FileDescription"};
      for (const std::wstring& base : bases) {
        for (const wchar_t* field : kFields) {
          if (QueryVerString(data.data(), base, field, &vendor)) break;
        }
        if (!vendor.empty()) break;
      }
    }
  }
  std::lock_guard<std::mutex> lk(mu);
  cache[key] = vendor;
  return vendor;
}

// "avghookx.dll(AVG Technologies)" | "private-memory" (العنوان مش في أي موديول،
// غالبًا trampoline محقون) | "unknown-module".
std::string DescribeAddressOwner(const void* addr) {
  HMODULE m = nullptr;
  if (!addr ||
      !::GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS |
                                GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                            reinterpret_cast<LPCWSTR>(addr), &m) ||
      !m) {
    return "private-memory";
  }
  wchar_t buf[MAX_PATH * 2];
  const DWORD n = ::GetModuleFileNameW(m, buf, ARRAYSIZE(buf));
  if (n == 0 || n >= ARRAYSIZE(buf)) return "unknown-module";
  const std::wstring path(buf, n);
  const std::string name = CleanTag(Narrow(LowerW(BaseName(path))), 28);
  if (name.empty()) return "unknown-module";
  const std::string vendor = CleanTag(ModuleVendor(path), 22);
  return vendor.empty() ? name : name + "(" + vendor + ")";
}

bool DecodeJumpTarget(const BYTE* p, const BYTE** target) {
  if (p[0] == 0xE9 || p[0] == 0xE8) {  // jmp/call rel32
    int32_t rel = 0;
    std::memcpy(&rel, p + 1, 4);
    *target = p + 5 + rel;
    return true;
  }
  if (p[0] == 0xFF && p[1] == 0x25) {  // jmp qword ptr [rip+rel32]
    int32_t rel = 0;
    std::memcpy(&rel, p + 2, 4);
    const BYTE* const* slot = reinterpret_cast<const BYTE* const*>(p + 6 + rel);
    *target = *slot;
    return true;
  }
  if (p[0] == 0x48 && p[1] == 0xB8 && p[10] == 0xFF && p[11] == 0xE0) {
    std::memcpy(target, p + 2, sizeof(*target));  // mov rax, imm64; jmp rax
    return true;
  }
  return false;
}

// بايتات الدالة من ملف الـ DLL على القرص (أول kProbe بايت عند الـ RVA).
bool DiskBytesAtRva(const std::wstring& path, DWORD rva, BYTE* out) {
  HANDLE h = ::CreateFileW(path.c_str(), GENERIC_READ,
                           FILE_SHARE_READ | FILE_SHARE_DELETE, nullptr,
                           OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (h == INVALID_HANDLE_VALUE) return false;
  bool ok = false;
  BYTE hdr[4096];
  DWORD got = 0;
  if (::ReadFile(h, hdr, sizeof(hdr), &got, nullptr) &&
      got >= sizeof(IMAGE_DOS_HEADER)) {
    const auto* dos = reinterpret_cast<const IMAGE_DOS_HEADER*>(hdr);
    if (dos->e_magic == IMAGE_DOS_SIGNATURE && dos->e_lfanew > 0 &&
        static_cast<DWORD>(dos->e_lfanew) + sizeof(IMAGE_NT_HEADERS) < got) {
      const auto* nt =
          reinterpret_cast<const IMAGE_NT_HEADERS*>(hdr + dos->e_lfanew);
      if (nt->Signature == IMAGE_NT_SIGNATURE) {
        const IMAGE_SECTION_HEADER* sec = IMAGE_FIRST_SECTION(nt);
        for (WORD i = 0; i < nt->FileHeader.NumberOfSections; ++i) {
          if (reinterpret_cast<const BYTE*>(sec + i + 1) > hdr + got) break;
          const DWORD va = sec[i].VirtualAddress;
          const DWORD raw = sec[i].SizeOfRawData;
          if (rva >= va && rva + kProbe <= va + raw) {
            LARGE_INTEGER off;
            off.QuadPart =
                static_cast<LONGLONG>(sec[i].PointerToRawData) + (rva - va);
            DWORD read = 0;
            ok = ::SetFilePointerEx(h, off, nullptr, FILE_BEGIN) &&
                 ::ReadFile(h, out, kProbe, &read, nullptr) && read == kProbe;
            break;
          }
        }
      }
    }
  }
  ::CloseHandle(h);
  return ok;
}

// [owner] (اختياري): لو لقينا hook وعرفنا صاحبه بيتكتب هنا (راجع DescribeAddressOwner).
std::string CheckOneHook(const HookTarget& t, std::string* owner_out = nullptr) {
  HMODULE m = ::GetModuleHandleW(t.module);
  if (!m) return "";
  const FARPROC proc = ::GetProcAddress(m, t.func);
  if (!proc) return "";
  const BYTE* mem = reinterpret_cast<const BYTE*>(proc);

  HMODULE owner = nullptr;
  if (!::GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS |
                                GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                            reinterpret_cast<LPCWSTR>(mem), &owner) ||
      !owner) {
    if (owner_out) *owner_out = "private-memory";
    return std::string("eat:") + t.func;  // العنوان في ذاكرة خاصة مش في موديول
  }
  if (!AddressInSystemModule(mem)) {
    if (owner_out) *owner_out = DescribeAddressOwner(mem);
    return std::string("eat:") + t.func;
  }

  wchar_t pbuf[MAX_PATH * 2];
  const DWORD pn = ::GetModuleFileNameW(owner, pbuf, ARRAYSIZE(pbuf));
  if (pn == 0 || pn >= ARRAYSIZE(pbuf)) return "";
  const std::wstring path(pbuf, pn);

  // الكاش بيحفظ كمان حالة "مش قادرين نقرا القرص" (ok=false) عشان ما نفتحش الملف
  // من جديد كل فحص دوري (القايمة بقت أطول بكتير).
  struct DiskProbe {
    bool ok;
    std::array<BYTE, kProbe> bytes;
  };
  // 🔒 [تقوية فحص الـ hooks] الدالة دي بقت بتتنادى من thread المراقبة ومن الفحص
  // الدوري في نفس الوقت، فالكاش محمي بـ mutex (كان static map من غير قفل).
  static std::mutex disk_cache_mu;
  static std::map<std::string, DiskProbe> disk_cache;
  const std::string key = Narrow(LowerW(path)) + "!" + t.func;
  DiskProbe cached{};
  {
    std::lock_guard<std::mutex> lk(disk_cache_mu);
    auto it = disk_cache.find(key);
    if (it == disk_cache.end()) {
      const DWORD rva = static_cast<DWORD>(mem - reinterpret_cast<const BYTE*>(owner));
      DiskProbe probe{};
      probe.ok = DiskBytesAtRva(path, rva, probe.bytes.data());
      it = disk_cache.emplace(key, probe).first;
    }
    cached = it->second;
  }
  if (!cached.ok) return "";  // مش قادرين نحكم
  if (std::memcmp(mem, cached.bytes.data(), kProbe) == 0) return "";

  const BYTE* target = nullptr;
  const bool decoded = DecodeJumpTarget(mem, &target) && target;
  if (decoded && AddressInSystemModule(target)) {
    return "";  // تعديل الـ loader الشرعي
  }
  // لو التحويلة قفزة معروفة نعرف رايحة لمين؛ غير كده (بايتات مبدّلة) مفيش صاحب.
  if (owner_out && decoded) *owner_out = DescribeAddressOwner(target);
  return std::string("patch:") + t.func;
}

struct HookScan {
  std::string critical;  // → hook_signal (بتتحجب حسب إعداد api_hook)
  std::string info;      // → hook_info (تشخيص فقط، عمرها ما بتحجب)
  // أصحاب الـ hooks (مفصولين بـ ";"، أقصاها ٣ + عدّاد): "avghookx.dll(AVG...)".
  std::string critical_owners;
  std::string info_owners;
};

std::string JoinOwners(const std::set<std::string>& owners) {
  constexpr size_t kMaxOwnersListed = 3;
  std::string out;
  size_t shown = 0;
  for (const std::string& o : owners) {
    if (shown < kMaxOwnersListed) {
      if (!out.empty()) out += ';';
      out += o;
    }
    ++shown;
  }
  if (shown > kMaxOwnersListed) {
    out += ";+" + std::to_string(shown - kMaxOwnersListed);
  }
  return out;
}

// 🔒 [بند 1 - IAT] قايمة الأهداف طلعت لمستوى الـ namespace (كانت static جوّه
// DetectApiHooks) عشان DetectIatHooks تستخدم نفس مصدر الأسماء الحرجة بدل نسخة
// تانية ممكن تنحرف عنها.
using T = HookTier;
static const HookTarget kTargets[] = {
      // ── Anti-debug ──────────────────────────────────────────────────────
      {L"ntdll.dll", "NtQueryInformationProcess", T::kCritical},
      {L"ntdll.dll", "NtQueryInformationThread", T::kCritical},
      {L"kernelbase.dll", "IsDebuggerPresent", T::kCritical},
      {L"kernelbase.dll", "CheckRemoteDebuggerPresent", T::kCritical},

      // ── حماية التصوير (الـ syscall الحقيقي في win32u هو هدف شائع) ─────────
      {L"user32.dll", "SetWindowDisplayAffinity", T::kCritical},
      {L"user32.dll", "GetWindowDisplayAffinity", T::kCritical},
      {L"win32u.dll", "NtUserSetWindowDisplayAffinity", T::kCritical},
      {L"win32u.dll", "NtUserGetWindowDisplayAffinity", T::kCritical},

      // ── سلامة الملفات والتوقيعات (التحقق من توقيع / hash / RNG) ───────────
      {L"bcrypt.dll", "BCryptVerifySignature", T::kCritical},
      {L"bcrypt.dll", "BCryptImportKeyPair", T::kCritical},
      {L"bcrypt.dll", "BCryptHash", T::kCritical},
      {L"bcrypt.dll", "BCryptCreateHash", T::kCritical},
      {L"bcrypt.dll", "BCryptHashData", T::kCritical},
      {L"bcrypt.dll", "BCryptFinishHash", T::kCritical},
      {L"bcrypt.dll", "BCryptGenRandom", T::kCritical},
      {L"wintrust.dll", "WinVerifyTrust", T::kCritical},

      // ── بصمة الجهاز (SMBIOS) + كشف جلسة Remote Desktop + الوقت ───────────
      {L"kernelbase.dll", "GetSystemFirmwareTable", T::kCritical},
      {L"wtsapi32.dll", "WTSQuerySessionInformationW", T::kCritical},
      {L"user32.dll", "GetSystemMetrics", T::kCritical},
      {L"kernelbase.dll", "GetTickCount64", T::kCritical},

      // ── تصليب العملية (لو اتعملهم hook = اتعطّلوا قبل ما نشتغل) ───────────
      {L"kernelbase.dll", "SetProcessMitigationPolicy", T::kCritical},
      {L"kernelbase.dll", "SetDefaultDllDirectories", T::kCritical},
      {L"kernelbase.dll", "SetDllDirectoryW", T::kCritical},

      // ── عدّ الموديولات/الـ threads/الذاكرة: إخفاء DLL محقون بيعدّي من هنا،
      //    ودوال بنستخدمها إحنا نفسنا في فحص الـ hooks (self-protection) ───────
      {L"kernel32.dll", "CreateToolhelp32Snapshot", T::kCritical},
      {L"kernel32.dll", "Thread32First", T::kCritical},
      {L"kernel32.dll", "Thread32Next", T::kCritical},
      {L"kernel32.dll", "Module32FirstW", T::kCritical},
      {L"kernel32.dll", "Module32NextW", T::kCritical},
      {L"kernelbase.dll", "K32EnumProcessModules", T::kCritical},
      {L"kernelbase.dll", "K32GetModuleInformation", T::kCritical},
      {L"kernelbase.dll", "K32GetMappedFileNameW", T::kCritical},
      {L"kernelbase.dll", "GetModuleFileNameW", T::kCritical},
      {L"kernelbase.dll", "GetModuleHandleExW", T::kCritical},
      {L"kernelbase.dll", "VirtualQuery", T::kCritical},

      // ── [تطوير ٣] حماية ذاتية للإضافتين الجداد (لا سبب شرعي لـEDR/AV يعمل
      //    hook عليهم تحديدًا، فالخطر false-positive منهم منخفض زي باقي
      //    kCritical فوق): لو حد نجح يـhook الدالتين دول، التسجيل الفوري
      //    (LdrRegisterDllNotification) وفحص العملية الأب (عبر
      //    QueryFullProcessImageNameW) ممكن يتعطّلوا بصمت من غير ما نلاحظ ──
      {L"ntdll.dll", "LdrRegisterDllNotification", T::kCritical},
      {L"kernelbase.dll", "QueryFullProcessImageNameW", T::kCritical},

      // ═══ تشخيص فقط (EDR/AV بتعمل عليها hooks شرعية) ══════════════════════
      // أدوات إخفاء الـ debugger (ScyllaHide وأمثالها)
      {L"ntdll.dll", "NtSetInformationThread", T::kEdrProne},
      {L"ntdll.dll", "NtSetInformationProcess", T::kEdrProne},
      {L"ntdll.dll", "NtQueryObject", T::kEdrProne},
      {L"ntdll.dll", "NtQuerySystemInformation", T::kEdrProne},
      {L"ntdll.dll", "NtGetContextThread", T::kEdrProne},
      {L"ntdll.dll", "NtSetContextThread", T::kEdrProne},
      {L"ntdll.dll", "NtContinue", T::kEdrProne},
      {L"ntdll.dll", "KiUserExceptionDispatcher", T::kEdrProne},
      {L"ntdll.dll", "RtlAddVectoredExceptionHandler", T::kEdrProne},
      {L"kernelbase.dll", "SetUnhandledExceptionFilter", T::kEdrProne},
      {L"kernelbase.dll", "GetThreadContext", T::kEdrProne},
      {L"kernelbase.dll", "SetThreadContext", T::kEdrProne},
      // ذاكرة / عمليات / حقن
      {L"ntdll.dll", "NtAllocateVirtualMemory", T::kEdrProne},
      {L"ntdll.dll", "NtProtectVirtualMemory", T::kEdrProne},
      {L"ntdll.dll", "NtWriteVirtualMemory", T::kEdrProne},
      {L"ntdll.dll", "NtReadVirtualMemory", T::kEdrProne},
      {L"ntdll.dll", "NtQueryVirtualMemory", T::kEdrProne},
      {L"ntdll.dll", "NtCreateSection", T::kEdrProne},
      {L"ntdll.dll", "NtMapViewOfSection", T::kEdrProne},
      {L"ntdll.dll", "NtUnmapViewOfSection", T::kEdrProne},
      {L"ntdll.dll", "NtCreateThreadEx", T::kEdrProne},
      {L"ntdll.dll", "NtQueueApcThread", T::kEdrProne},
      {L"ntdll.dll", "NtResumeThread", T::kEdrProne},
      {L"ntdll.dll", "NtOpenProcess", T::kEdrProne},
      {L"ntdll.dll", "NtTerminateProcess", T::kEdrProne},
      {L"kernelbase.dll", "VirtualProtect", T::kEdrProne},
      {L"kernelbase.dll", "VirtualAlloc", T::kEdrProne},
      {L"kernelbase.dll", "TerminateProcess", T::kEdrProne},
      // تحميل الـ DLLs
      {L"ntdll.dll", "LdrLoadDll", T::kEdrProne},
      {L"kernelbase.dll", "LoadLibraryExW", T::kEdrProne},
      {L"kernelbase.dll", "LoadLibraryA", T::kEdrProne},
      // ملفات / registry / drivers (تزييف بصمة الجهاز بيعدّي من هنا)
      {L"ntdll.dll", "NtCreateFile", T::kEdrProne},
      {L"ntdll.dll", "NtOpenFile", T::kEdrProne},
      {L"ntdll.dll", "NtReadFile", T::kEdrProne},
      {L"ntdll.dll", "NtDeviceIoControlFile", T::kEdrProne},
      {L"ntdll.dll", "NtOpenKey", T::kEdrProne},
      {L"ntdll.dll", "NtQueryValueKey", T::kEdrProne},
      {L"kernelbase.dll", "CreateFileW", T::kEdrProne},
      {L"kernelbase.dll", "ReadFile", T::kEdrProne},
      {L"kernelbase.dll", "DeviceIoControl", T::kEdrProne},
      {L"kernelbase.dll", "RegOpenKeyExW", T::kEdrProne},
      {L"kernelbase.dll", "RegGetValueW", T::kEdrProne},
      {L"kernelbase.dll", "RegQueryValueExW", T::kEdrProne},
      // إدخال/نوافذ (كشف التحكم عن بُعد وفوكس النافذة)
      {L"user32.dll", "SetWindowsHookExW", T::kEdrProne},
      {L"user32.dll", "SendInput", T::kEdrProne},
      {L"user32.dll", "mouse_event", T::kEdrProne},
      {L"user32.dll", "GetForegroundWindow", T::kEdrProne},
      {L"user32.dll", "FindWindowW", T::kEdrProne},
      {L"user32.dll", "GetWindowThreadProcessId", T::kEdrProne},
};

// ---------------------------------------------------------------------------
// 🔒 [بند 1 - IAT Integrity] فحص CheckOneHook بيتأكد إن *جسم* الدالة الحقيقية
// (kernelbase!IsDebuggerPresent مثلًا) سليم. لكن فيه طريقة تانية: التلاعب بجدول
// استيراد Medaad.exe نفسه (IAT) عشان النداءات تتحوّل لكود تاني، والدالة الأصلية
// تفضل نضيفة ١٠٠٪. هنا بنقارن كل خانة IAT (العنوان اللي البرنامج بينده عليه فعليًا
// دلوقتي) بالعنوان الحقيقي الطازة من GetProcAddress.
//
// ⚠️ نطاق الفحص (مقصود، مش عيب): بس الدوال المستوردة *static* (بتتربط وقت الـ
// linking: IsDebuggerPresent / user32 / bcrypt / wintrust / toolhelp...). الدوال
// اللي بتتجاب بـ GetProcAddress وقت التشغيل (NtQueryInformationProcess /
// NtQueryInformationThread / LdrRegisterDllNotification...) مالهاش خانة IAT
// أصلًا، فمش هتتغطى هنا (بتتغطى بفحص CheckOneHook).
//
// ⚠️ ليه بنطابق بالاسم على *كل* الـ descriptors مش بس بموديول kTargets؟ الـ exe
// بيستورد IsDebuggerPresent من KERNEL32.dll (اللي بتعمل forward لـ kernelbase)،
// بينما kTargets مسجّلاها تحت kernelbase.dll. لو طابقنا باسم الموديول بس كنا
// هنفوّت أغلب الدوال. العنوان المتوقع بيتحسب بـ GetProcAddress على نفس الموديول
// اللي في الـ descriptor (وبتمشي ورا الـ forwarders)، فالمقارنة سليمة.
//
// الـ PE بيتقرا يدويًا (بدل ImageDirectoryEntryToData) عشان: مفيش dbghelp.dll
// يتحمّل ولا دالة إضافية قابلة للـ hook، وكل RVA بيتراجع على SizeOfImage.
// ---------------------------------------------------------------------------
struct IatFinding {
  std::string func;
  std::string owner;  // مين صاحب العنوان اللي الخانة بتشاور عليه (DescribeAddressOwner)
};

std::vector<IatFinding> DetectIatHooks() {
  std::vector<IatFinding> out;

  // أسماء الدوال الحرجة بس (kEdrProne مالهاش دعوة: AV/EDR بتعدّل IAT/hooks شرعية).
  static const std::set<std::string> kCriticalNames = [] {
    std::set<std::string> names;
    for (const HookTarget& t : kTargets) {
      if (t.tier == HookTier::kCritical) names.insert(t.func);
    }
    return names;
  }();

  const HMODULE self = ::GetModuleHandleW(nullptr);
  if (!self) return out;
  const BYTE* const base = reinterpret_cast<const BYTE*>(self);

  const auto* dos = reinterpret_cast<const IMAGE_DOS_HEADER*>(base);
  if (dos->e_magic != IMAGE_DOS_SIGNATURE || dos->e_lfanew <= 0) return out;
  const auto* nt =
      reinterpret_cast<const IMAGE_NT_HEADERS*>(base + dos->e_lfanew);
  if (nt->Signature != IMAGE_NT_SIGNATURE) return out;

  const DWORD image_size = nt->OptionalHeader.SizeOfImage;
  const IMAGE_DATA_DIRECTORY& dir =
      nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT];
  if (dir.VirtualAddress == 0 || dir.Size == 0) return out;  // مفيش imports: fail-open

  // RVA + الطول لازم يفضلوا جوّه الـ image (حماية من header تالف/متلاعب فيه).
  const auto in_image = [image_size](ULONGLONG rva, ULONGLONG len) {
    return rva < image_size && len <= image_size - rva;
  };
  if (!in_image(dir.VirtualAddress, sizeof(IMAGE_IMPORT_DESCRIPTOR))) return out;

  constexpr size_t kMaxDescriptors = 512;  // سقف أمان ضد جدول مش بينتهي
  constexpr size_t kMaxThunks = 8192;
  constexpr size_t kMaxFindings = 16;

  const auto* desc =
      reinterpret_cast<const IMAGE_IMPORT_DESCRIPTOR*>(base + dir.VirtualAddress);
  for (size_t d = 0; d < kMaxDescriptors; ++d, ++desc) {
    if (!in_image(reinterpret_cast<const BYTE*>(desc) - base,
                  sizeof(IMAGE_IMPORT_DESCRIPTOR))) {
      break;
    }
    // آخر descriptor كله أصفار (Characteristics/OriginalFirstThunk مشتركين في union).
    if (desc->Name == 0 && desc->FirstThunk == 0) break;
    // من غير INT (OriginalFirstThunk=0) مفيش أسماء نطابق بيها → نتخطّى (fail-open).
    if (desc->Name == 0 || desc->OriginalFirstThunk == 0 ||
        desc->FirstThunk == 0 || !in_image(desc->Name, 2) ||
        !in_image(desc->OriginalFirstThunk, sizeof(IMAGE_THUNK_DATA)) ||
        !in_image(desc->FirstThunk, sizeof(IMAGE_THUNK_DATA))) {
      continue;
    }

    const char* const module_name = reinterpret_cast<const char*>(base + desc->Name);
    const HMODULE module = ::GetModuleHandleA(module_name);
    if (!module) continue;  // مش محمّل (مثلًا delay) → مش قادرين نحكم

    const auto* int_thunk =
        reinterpret_cast<const IMAGE_THUNK_DATA*>(base + desc->OriginalFirstThunk);
    const auto* iat_thunk =
        reinterpret_cast<const IMAGE_THUNK_DATA*>(base + desc->FirstThunk);

    for (size_t i = 0; i < kMaxThunks; ++i) {
      if (!in_image(reinterpret_cast<const BYTE*>(int_thunk + i) - base,
                    sizeof(IMAGE_THUNK_DATA)) ||
          !in_image(reinterpret_cast<const BYTE*>(iat_thunk + i) - base,
                    sizeof(IMAGE_THUNK_DATA))) {
        break;
      }
      const ULONGLONG name_ref = int_thunk[i].u1.AddressOfData;
      if (name_ref == 0) break;                          // نهاية الـ INT للـ descriptor ده
      if (IMAGE_SNAP_BY_ORDINAL(int_thunk[i].u1.Ordinal)) continue;  // استيراد بالرقم
      if (!in_image(name_ref, sizeof(WORD) + 2)) continue;

      const auto* by_name =
          reinterpret_cast<const IMAGE_IMPORT_BY_NAME*>(base + name_ref);
      // الاسم لازم يخلص جوّه الـ image (strnlen على الحد الأقصى المتاح).
      const size_t max_len = std::min<size_t>(
          128, static_cast<size_t>(image_size - name_ref) - sizeof(WORD));
      const char* nm = reinterpret_cast<const char*>(by_name->Name);
      size_t len = 0;
      while (len < max_len && nm[len] != '\0') ++len;
      if (len == 0 || len == max_len) continue;
      const std::string func(nm, len);
      if (kCriticalNames.find(func) == kCriticalNames.end()) continue;

      const FARPROC expected = ::GetProcAddress(module, func.c_str());
      if (!expected) continue;
      const ULONGLONG current = iat_thunk[i].u1.Function;
      if (current == reinterpret_cast<ULONGLONG>(expected)) continue;

      IatFinding f;
      f.func = func;
      f.owner = DescribeAddressOwner(reinterpret_cast<const void*>(current));
      out.push_back(std::move(f));
      if (out.size() >= kMaxFindings) return out;
    }
  }
  return out;
}

HookScan DetectApiHooks(bool critical_only = false) {
  // سقف لطول الإشارة (بتتبعت للسيرفر وتتكتب في اللوج): أول ٦ بس + عدّاد الباقي.
  constexpr int kMaxListed = 6;
  HookScan out;
  int n_crit = 0, n_info = 0;
  std::set<std::string> crit_owners, info_owners;
  for (const HookTarget& t : kTargets) {
    // المراقب المستمر بيفحص الدوال الحرجة بس (أرخص بكتير، وهي اللي بتتحجب).
    if (critical_only && t.tier != HookTier::kCritical) continue;
    std::string owner;
    const std::string s = CheckOneHook(t, &owner);
    if (s.empty()) continue;
    if (!owner.empty()) {
      std::set<std::string>& owners =
          (t.tier == HookTier::kCritical) ? crit_owners : info_owners;
      if (owners.size() < 8) owners.insert(owner);
    }
    std::string& dst = (t.tier == HookTier::kCritical) ? out.critical : out.info;
    int& n = (t.tier == HookTier::kCritical) ? n_crit : n_info;
    if (n < kMaxListed) {
      if (!dst.empty()) dst += ',';
      dst += s;
    }
    ++n;
  }

  // 🔒 [بند 1 - IAT] نفس تصنيف kCritical (حجب فوري + latch لحد إعادة التشغيل): مفيش
  // سبب شرعي إن حد يعدّل IAT بتاع exe موقّع. بيتنادى من الفحص الدوري ومن المراقب
  // المستمر (critical_only) معًا، فبيتغطّى زي باقي الـ hooks الحرجة. الإشارة
  // "iat:<func>" بتمشي في نفس مسار hook_signal/hook_latched من غير تعديل في Dart.
  for (const IatFinding& f : DetectIatHooks()) {
    if (!f.owner.empty() && crit_owners.size() < 8) crit_owners.insert(f.owner);
    if (n_crit < kMaxListed) {
      if (!out.critical.empty()) out.critical += ',';
      out.critical += "iat:" + f.func;
    }
    ++n_crit;
  }
  if (n_crit > kMaxListed) out.critical += ",+" + std::to_string(n_crit - kMaxListed);
  if (n_info > kMaxListed) out.info += ",+" + std::to_string(n_info - kMaxListed);
  out.critical_owners = JoinOwners(crit_owners);
  out.info_owners = JoinOwners(info_owners);
  return out;
}
#else
struct HookScan {
  std::string critical;
  std::string info;
  std::string critical_owners;
  std::string info_owners;
};
HookScan DetectApiHooks(bool = false) { return HookScan{}; }
#endif

// ---------------------------------------------------------------------------
// 🔒 [تقوية فحص الـ hooks] مراقب مستمر + latch.
// الفحص الدوري (كل 4-7 ثواني) بياخد لقطة بس: hook يتركّب ويتشال بينهم مش بيتلقط.
// هنا thread خاص بيفحص الدوال الحرجة (kCritical بس) كل ~120-280ms (عشوائي) وأول
// ما يلقط hook بيسجّله في latch **دايم** (مش بيتصفّر حتى لو الـ hook اتشال) —
// فالنافذة الميتة بتتقلّص من ثواني لمللي ثواني، واللي اتلقط مرة بيفضل ظاهر لـ Dart
// في كل فحص دوري بعدها. مفيش حل polling بيقفلها 100%: مهاجم بيركّب hook ويستخدمه
// ويشيله في أقل من ~120ms لسه ممكن يعدّي (الإشارات التانية: dll_notify /
// foreign_thread / code_injection بتغطي الأثر اللي بيسيبه عادة).
// ---------------------------------------------------------------------------
// عدد مرات الرصد المتتالية (لنفس الإشارة) اللازمة قبل الـ latch. 1 = من أول رصد
// (قرار صريح: فوري، من غير تأكيد تاني). الـ latch ماسك kCritical بس (الدوال
// القوية)؛ kEdrProne تشخيص فقط ومش بتدخل الـ latch ولا بتبلّغ Dart.
// ارفعه لـ 2 لو ظهرت false positives عابرة من تقارير event=api_hook.
constexpr int kHookLatchConfirmations = 1;
constexpr DWORD kHookWatchdogMinMs = 120;
constexpr DWORD kHookWatchdogJitterMs = 160;
constexpr ULONGLONG kHookGateMinGapMs = 250;
constexpr size_t kHookLatchMaxDistinct = 32;
constexpr size_t kHookLatchListed = 6;

std::mutex g_hook_mu;  // بيحمي المتغيرات الاتنين تحت
std::set<std::string> g_hook_latched_set;
std::set<std::string> g_hook_latched_owners;  // أصحاب الـ hooks (محمي بـ g_hook_mu)
int g_hook_latched_hits = 0;
std::atomic<uint32_t> g_hook_beat{0};
std::atomic<ULONGLONG> g_hook_last_scan_tick{0};
std::atomic<bool> g_hook_wd_active{false};
std::atomic<bool> g_hook_enforced{false};

// 🔒 callback الإبلاغ الفوري لـ Dart (بيتسجّل من app_secret_channel.cpp).
std::atomic<void (*)()> g_hook_notifier{nullptr};

// [signal] بصيغة DetectApiHooks: "patch:A,eat:B,+2".
// [notify]: true = لو ده رصد *جديد* (أول مرة، أو دالة حرجة ما كانتش في الـ latch)
// ابعت إشعار فوري لـ Dart عشان يعمل فحص + حجب دلوقتي. false من الفحص الدوري
// (Dart أصلًا جوّه فحص وهياخد hookSignal في نفس النتيجة). الإشعار بيتبعت بعد
// ما القفل يتفك، ومش بيتكرر مع كل فحص للمراقب (بس لما يبقى فيه جديد).
void LatchHook(const std::string& signal, const std::string& owners,
               bool notify = true) {
  bool fresh = false;
  {
    std::lock_guard<std::mutex> lk(g_hook_mu);
    if (g_hook_latched_hits == 0) fresh = true;
    ++g_hook_latched_hits;
    const size_t before = g_hook_latched_set.size();
    size_t start = 0;
    while (start <= signal.size()) {
      size_t end = signal.find(',', start);
      if (end == std::string::npos) end = signal.size();
      const std::string tok = signal.substr(start, end - start);
      if (!tok.empty() && tok[0] != '+' &&
          g_hook_latched_set.size() < kHookLatchMaxDistinct) {
        g_hook_latched_set.insert(tok);
      }
      start = end + 1;
    }
    if (g_hook_latched_set.size() > before) fresh = true;
    // أصحاب الـ hooks ("a.dll(X);b.dll(Y);+2") — بنتخطى عدّاد "+N".
    size_t ostart = 0;
    while (ostart <= owners.size()) {
      size_t oend = owners.find(';', ostart);
      if (oend == std::string::npos) oend = owners.size();
      const std::string o = owners.substr(ostart, oend - ostart);
      if (!o.empty() && o[0] != '+' && g_hook_latched_owners.size() < 8) {
        g_hook_latched_owners.insert(o);
      }
      ostart = oend + 1;
    }
  }
  if (fresh && notify) {
    void (*fn)() = g_hook_notifier.load();
    if (fn) fn();
  }
}

std::string LatchedText(int* hits) {
  std::lock_guard<std::mutex> lk(g_hook_mu);
  if (hits) *hits = g_hook_latched_hits;
  std::string text;
  size_t shown = 0;
  for (const std::string& t : g_hook_latched_set) {
    if (shown < kHookLatchListed) {
      if (!text.empty()) text += ',';
      text += t;
    }
    ++shown;
  }
  if (shown > kHookLatchListed) {
    text += ",+" + std::to_string(shown - kHookLatchListed);
  }
  return text;
}

std::string LatchedOwnersText() {
  std::lock_guard<std::mutex> lk(g_hook_mu);
  constexpr size_t kMaxOwnersListed = 3;
  std::string text;
  size_t shown = 0;
  for (const std::string& o : g_hook_latched_owners) {
    if (shown < kMaxOwnersListed) {
      if (!text.empty()) text += ';';
      text += o;
    }
    ++shown;
  }
  if (shown > kMaxOwnersListed) {
    text += ";+" + std::to_string(shown - kMaxOwnersListed);
  }
  return text;
}

bool HookLatched() {
  std::lock_guard<std::mutex> lk(g_hook_mu);
  return g_hook_latched_hits > 0;
}

std::string ScanCriticalHooksOnce(std::string* owners = nullptr) {
  const HookScan hs = DetectApiHooks(true);
  g_hook_last_scan_tick.store(::GetTickCount64());
  if (owners) *owners = hs.critical_owners;
  return hs.critical;
}

DWORD WINAPI HookWatchdogMain(LPVOID) {
  uint32_t rnd = static_cast<uint32_t>(::GetTickCount()) ^
                 (static_cast<uint32_t>(::GetCurrentThreadId()) * 2654435761u);
  if (rnd == 0) rnd = 0x9E3779B9u;
  std::string last;
  int streak = 0;
  for (;;) {
    try {
      std::string owners;
      const std::string sig = ScanCriticalHooksOnce(&owners);
      if (!sig.empty()) {
        if (sig == last) {
          ++streak;
        } else {
          last = sig;
          streak = 1;
        }
        if (streak >= kHookLatchConfirmations) LatchHook(sig, owners);
      } else {
        last.clear();
        streak = 0;
      }
    } catch (...) {
      // أي استثناء عابر (bad_alloc...) ما يوقّفش المراقب.
    }
    g_hook_beat.fetch_add(1, std::memory_order_relaxed);
    rnd ^= rnd << 13;  // xorshift32: عشوائية بسيطة تكفي لتفادي نمط توقيت ثابت
    rnd ^= rnd >> 17;
    rnd ^= rnd << 5;
    ::Sleep(kHookWatchdogMinMs + (rnd % kHookWatchdogJitterMs));
  }
}

void DoStartHookWatchdog() {
  bool expected = false;
  if (!g_hook_wd_active.compare_exchange_strong(expected, true)) return;
  HANDLE h = ::CreateThread(nullptr, 0, HookWatchdogMain, nullptr, 0, nullptr);
  if (!h) {
    g_hook_wd_active.store(false);  // fail-open (Dart بيسجّل إنه مش شغّال)
    return;
  }
  ::CloseHandle(h);
}

bool DoHookGateAllowsSecret() {
  // فحص فوري (بحد أدنى بين فحصين) عشان hook موجود *دلوقتي* يتسجّل حتى لو
  // المراقب لسه ما لحقوش. السر ما بيتمنعش إلا لو api_hook مفعّل للحجب.
  const ULONGLONG now = ::GetTickCount64();
  if (now - g_hook_last_scan_tick.load() >= kHookGateMinGapMs) {
    std::string owners;
    const std::string sig = ScanCriticalHooksOnce(&owners);
    if (!sig.empty()) LatchHook(sig, owners);
  }
  if (!g_hook_enforced.load()) return true;
  return !HookLatched();
}

void SnapshotHookWatchdog(NativeCheckResult* r) {
  r->hook_watchdog_active = g_hook_wd_active.load();
  r->hook_watchdog_beat =
      static_cast<int>(g_hook_beat.load(std::memory_order_relaxed) & 0x7FFFFFFFu);
  int hits = 0;
  r->hook_latched = LatchedText(&hits);
  r->hook_latched_owners = LatchedOwnersText();
  r->hook_latched_hits = hits;
}

// ---------------------------------------------------------------------------
// 🔒 [المرحلة 2 - ٣] مناطق الذاكرة الخاصة القابلة للتنفيذ (كود محقون/مُحمَّل يدويًا
// مش ظاهر في قايمة الموديولات). بنرجّع أعداد بس؛ الحكم (النمو عن أول فحص) في Dart.
// ---------------------------------------------------------------------------
void ScanExecutablePrivate(NativeCheckResult* r) {
  SYSTEM_INFO si;
  ::GetSystemInfo(&si);
  const BYTE* addr = static_cast<const BYTE*>(si.lpMinimumApplicationAddress);
  const BYTE* const max_addr =
      static_cast<const BYTE*>(si.lpMaximumApplicationAddress);
  ULONGLONG rwx_bytes = 0;
  MEMORY_BASIC_INFORMATION mbi;
  for (int guard = 0; addr < max_addr && guard < 200000; ++guard) {
    if (::VirtualQuery(addr, &mbi, sizeof(mbi)) != sizeof(mbi)) break;
    if (mbi.State == MEM_COMMIT && mbi.Type == MEM_PRIVATE) {
      const DWORD prot = mbi.Protect & 0xFF;
      const bool rwx =
          prot == PAGE_EXECUTE_READWRITE || prot == PAGE_EXECUTE_WRITECOPY;
      if (rwx || prot == PAGE_EXECUTE || prot == PAGE_EXECUTE_READ) {
        ++r->exec_private_regions;
        if (rwx) {
          ++r->rwx_private_regions;
          rwx_bytes += mbi.RegionSize;
        }
      }
    }
    const BYTE* next = static_cast<const BYTE*>(mbi.BaseAddress) + mbi.RegionSize;
    if (next <= addr) break;
    addr = next;
  }
  r->rwx_private_kb = static_cast<int>(std::min<ULONGLONG>(rwx_bytes / 1024, 2000000000ULL));
}

// ---------------------------------------------------------------------------
// 🔒 [تحسين الدقة - ١] مصدر الذاكرة بدل الحكم على العنوان لوحده.
// "العنوان برّه أي موديول في PEB" كافي للتشخيص بس مش للحجب: برامج antivirus/EDR
// وقارئات الشاشة ممكن تشغّل threads بعناوين مش ظاهرة في قايمة الـPEB. فبنعمل
// VirtualQuery واحد مستهدف على العنوان ده بالذات (مش مسح كامل) ونحكم بالنوع:
//  • MEM_IMAGE   : مربوطة بملف على القرص. بنجيب مساره (GetMappedFileName) ونطبّق
//                  نفس منطق الثقة بتاع فحص الـDLL غير الموثوق (مجلد التطبيق /
//                  ويندوز / قايمة الأسماء / توقيع Authenticode). موثوق = تجاهل
//                  تام (مش حتى إشارة ضعيفة). غير موثوق/مسار مجهول = "image".
//  • MEM_PRIVATE : مش مربوطة بملف خالص = توقيع manual mapping الحقيقي → "private".
//  • MEM_MAPPED  : section مش image (shared memory...) → "mapped" (ضعيفة).
//  • State != COMMIT : الذاكرة اتحرّرت بين قراءة الـthread والاستعلام (race
//                  عابر، thread بيتقفل) → تجاهل.
// ---------------------------------------------------------------------------

// بيحوّل مسار NT (\Device\HarddiskVolumeN\...) لمسار DOS (C:\...). false = مش
// قادرين نحوّله (مسار شبكة مثلًا) → المستدعي بيعتبره غير موثوق (مش بنوسّع الثقة
// عند الشك).
bool NtPathToDosPath(const std::wstring& nt, std::wstring* dos) {
  wchar_t drives[512] = {};
  const DWORD n = ::GetLogicalDriveStringsW(ARRAYSIZE(drives) - 1, drives);
  if (n == 0 || n >= ARRAYSIZE(drives)) return false;
  const std::wstring lnt = LowerW(nt);
  for (const wchar_t* p = drives; *p; p += std::wcslen(p) + 1) {
    wchar_t drive[3] = {p[0], L':', L'\0'};
    wchar_t target[1024] = {};
    if (!::QueryDosDeviceW(drive, target, ARRAYSIZE(target))) continue;
    const std::wstring dev = LowerW(std::wstring(target));  // أول سلسلة بس
    if (dev.empty() || lnt.size() <= dev.size()) continue;
    if (lnt.compare(0, dev.size(), dev) == 0 && lnt[dev.size()] == L'\\') {
      *dos = std::wstring(drive) + nt.substr(dev.size());
      return true;
    }
  }
  return false;
}

// ---------------------------------------------------------------------------
// 🔒 [سياسة الثقة] حالة الثقة بمجلد التطبيق.
// قبل كده أي ملف مساره بيبدأ بمجلد التطبيق كان "موثوق" تلقائي، فأي DLL يتزرع
// جنب الـ exe (DLL sideloading، أو حتى بعد الإقلاع) كان بيعدّي من كل الفحوصات.
// دلوقتي بنعتمد على قايمة المانيفست الموقّع (integrity.manifest: SHA-256 متحقق
// منه وقت الإقلاع، وفحص "ملف زيادة" في نفس الفحص):
//  • kStrict  : الموثوق هو بس الملف اللي مساره النسبي في القايمة.
//  • kLegacy  : مفيش مانيفست متحقق منه (بناء محلي / فحص فاشل) → السلوك القديم.
//  • kPending : القايمة لسه ما وصلتش (بين main() الأولى والـintegrity). كولباك
//               الإشعار الفوري بيأجّل تحميلات مجلد التطبيق ويقيّمها بعدين.
// ---------------------------------------------------------------------------
enum class AppTrustState { kPending, kStrict, kLegacy };
enum class AppTrust { kListed, kUnlisted, kLegacy, kPending };

// قفل واحد بيحمي حالة الإشعار الفوري وحالة الثقة معًا: كولباك الـloader بياخد
// قفل واحد بس (مفيش تداخل أقفال → مفيش deadlock). متعرّف هنا (مش مع باقي حالة
// الإشعار) عشان IsTrustedModulePath تحت محتاجاه.
CRITICAL_SECTION g_dll_notify_lock;
bool g_dll_notify_lock_ready = false;
AppTrustState g_app_trust_state = AppTrustState::kPending;
std::set<std::wstring> g_app_allowed;             // مسارات نسبية lowercase
std::vector<std::wstring> g_dll_notify_deferred;  // تحميلات مؤجّلة (مسار أصلي)
constexpr size_t kMaxDeferredLoads = 512;

// بيتنادى من thread واحد بس في البداية (main) قبل أي thread تاني يلمس القفل.
void EnsureDllNotifyLock() {
  if (!g_dll_notify_lock_ready) {
    ::InitializeCriticalSection(&g_dll_notify_lock);
    g_dll_notify_lock_ready = true;
  }
}

// [lpath] لازم يبدأ بـ[app_dir] (المستدعي بيتأكد).
AppTrust AppDirTrust(const std::wstring& lpath, const std::wstring& app_dir) {
  if (!g_dll_notify_lock_ready) return AppTrust::kPending;
  AppTrust result = AppTrust::kPending;
  ::EnterCriticalSection(&g_dll_notify_lock);
  switch (g_app_trust_state) {
    case AppTrustState::kLegacy:
      result = AppTrust::kLegacy;
      break;
    case AppTrustState::kStrict:
      result = g_app_allowed.count(lpath.substr(app_dir.size())) != 0
                   ? AppTrust::kListed
                   : AppTrust::kUnlisted;
      break;
    case AppTrustState::kPending:
      break;
  }
  ::LeaveCriticalSection(&g_dll_notify_lock);
  return result;
}

// 🔒 منطق الثقة في مسار DLL (مشترك بين فحص "DLL غير موثوق" وفحص الـthread الغريب
// عشان القرارين يفضلوا متطابقين): مجلد التطبيق / ويندوز / قايمة الأسماء /
// توقيع صالح = موثوق.
bool IsTrustedModulePath(const std::wstring& path,
                         const std::vector<std::wstring>& trusted_markers,
                         const std::wstring& app_dir,
                         const std::wstring& win_dir) {
  const std::wstring lpath = LowerW(path);
  if (IsInTrustedWindowsDir(lpath, win_dir)) return true;
  if (StartsWith(lpath, app_dir)) {
    // 🔒 [سياسة الثقة] جوّه مجلد التطبيق: الموثوق هو الملف المذكور في المانيفست
    // بس. ملف غير مذكور = غير موثوق نهائيًا، من غير عفو "الأسماء" ولا "موقّع"
    // (مفيش DLL شرعي المفروض يتحط هناك من غير ما يتضمّن في المانيفست).
    // kPending (القايمة لسه ما وصلتش) بيعتبر موثوق (fail-open، حالة نادرة).
    return AppDirTrust(lpath, app_dir) != AppTrust::kUnlisted;
  }
  const std::wstring lname = LowerW(BaseName(path));
  for (const std::wstring& t : trusted_markers) {
    if (lname.find(t) != std::wstring::npos) return true;
  }
  return IsModuleSigned(path);
}

// (نسخة الفحص السريع "الآمنة جوّه الـloader lock" بقت جوّه DllNotifyCallback نفسه
// تحت: مقارنة مسار/اسم بس، من غير IsModuleSigned لأنه بيعمل I/O وWinVerifyTrust
// وممكن يعمل deadlock جوّه الـloader lock.)

// ---------------------------------------------------------------------------
// 🔒 [تطوير ١] LdrRegisterDllNotification — إشعار فوري (event-driven) عند أي
// LoadLibrary جوّه عمليتنا، بدل الاعتماد على لقطة دورية (polling) ممكن تفوّت
// thread/موديول عمره مللي ثواني. التعريفات دي موجودة فعليًا في ntdll بس مش
// معلنة في winternl.h القياسي في كل نسخ الـ SDK، فبنعلنها إحنا بنفس التخطيط
// الثنائي الموثّق رسميًا من Microsoft (صفحة LdrRegisterDllNotification نفسها،
// devnotes). محمي بـ include-guard عشان لو نسخة أحدث من الـ SDK عرّفتها
// بالفعل.
// ---------------------------------------------------------------------------
#ifndef MEDAAD_LDR_DLL_NOTIFICATION_DECLARED
#define MEDAAD_LDR_DLL_NOTIFICATION_DECLARED
constexpr ULONG kMedaadLdrDllNotificationReasonLoaded = 1;

struct MedaadLdrDllLoadedData {
  ULONG Flags;
  const UNICODE_STRING* FullDllName;
  const UNICODE_STRING* BaseDllName;
  PVOID DllBase;
  ULONG SizeOfImage;
};

// الـunion الحقيقي فيه حالة Unloaded كمان، بس نفس التخطيط بالظبط لغرضنا
// (بنفحص الـReason قبل ما نلمس أي حقل)، فمستغنيين عن تعريفها لوحدها.
union MedaadLdrDllNotificationData {
  MedaadLdrDllLoadedData Loaded;
};

using MedaadLdrDllNotificationFn = VOID(NTAPI*)(
    ULONG NotificationReason,
    const MedaadLdrDllNotificationData* NotificationData, PVOID Context);
using LdrRegisterDllNotificationFn = LONG(NTAPI*)(
    ULONG Flags, MedaadLdrDllNotificationFn NotificationFunction,
    PVOID Context, PVOID* Cookie);
#endif  // MEDAAD_LDR_DLL_NOTIFICATION_DECLARED

struct DllNotifyContext {
  std::vector<std::wstring> trusted_markers;
  // 🔒 [استثناء مربوط بالمسار] مسارات كاملة (lowercase) لـ DLLs شرعية معروفة
  // من برّه ويندوز. المقارنة بالمسار الكامل بالتساوي (مش substring اسم)، فنفس
  // الاسم من أي مكان تاني (Desktop/Temp/AppData/مجلد التطبيق) يفضل غير موثوق.
  std::vector<std::wstring> anchored_paths;
  std::wstring app_dir;
  std::wstring win_dir;
};

// 🔒 [استثناء مربوط بالمسار] DLLs شرعية بتتحقن في كل العمليات على أجهزة معيّنة
// (مش أدوات اختراق) واسمها مش في trusted_markers. الاستثناء = اسم الملف + مجلده
// تحت Program Files بالظبط. Program Files مجلد المستخدم العادي مبيقدرش يكتب فيه
// (بخلاف الاسم لوحده اللي أي أداة تقدر تسمّي DLL بتاعها بيه).
// - nViewH64.dll: NVIDIA nView Desktop Manager (درايفر NVIDIA).
// ⚠️ الكولباك مبيفحصش التوقيع (loader lock)، لكن الفحص الدوري untrusted_module
// لسه بيتحقق من توقيع الملف ده لأنه مش في trusted_markers (طبقة تانية سليمة).
struct AnchoredModule {
  const wchar_t* rel_path;  // lowercase، نسبة لمجلد Program Files
};
constexpr AnchoredModule kAnchoredModules[] = {
    {L"nvidia corporation\\nview\\nviewh64.dll"},
};

// بيقرا مجلد Program Files من HKLM (المستخدم العادي مبيقدرش يكتب فيه، عكس
// متغيرات البيئة اللي ممكن تتغيّر قبل تشغيل التطبيق). بيتنادى وقت التسجيل
// برّه loader lock. لو القراءة فشلت: مسار ويندوز الافتراضي.
std::vector<std::wstring> ProgramFilesRootsLower() {
  std::vector<std::wstring> roots;
  static const wchar_t* const kValues[] = {L"ProgramFilesDir",
                                          L"ProgramW6432Dir"};
  for (const wchar_t* val : kValues) {
    wchar_t buf[MAX_PATH] = {};
    DWORD cb = sizeof(buf) - sizeof(wchar_t);
    const LSTATUS st = ::RegGetValueW(
        HKEY_LOCAL_MACHINE, L"SOFTWARE\\Microsoft\\Windows\\CurrentVersion", val,
        RRF_RT_REG_SZ | RRF_SUBKEY_WOW64_64KEY, nullptr, buf, &cb);
    if (st != ERROR_SUCCESS || buf[0] == L'\0') continue;
    std::wstring d = LowerW(std::wstring(buf));
    if (d.back() != L'\\') d += L'\\';
    if (std::find(roots.begin(), roots.end(), d) == roots.end()) {
      roots.push_back(std::move(d));
    }
  }
  if (roots.empty()) roots.push_back(L"c:\\program files\\");
  return roots;
}

// 🔒 حالة عامة طول عمر العملية (عمدًا من غير تنظيف — التسجيل نفسه مرة واحدة
// ومفيش استدعاء لإلغائه، فالحالة دي المفروض تفضل حية لحد خروج العملية).
bool g_dll_notify_registered = false;
DllNotifyContext* g_dll_notify_ctx = nullptr;
std::wstring g_dll_notify_untrusted_name;
std::wstring g_dll_notify_untrusted_path;
int g_dll_notify_untrusted_count = 0;
int g_dll_notify_total_count = 0;

// 🔒 [بصمة مجموعة DLLs - مؤيّد ضعيف بس، مش حاجب لوحده] بصمة Frida الأصلي مع الـ attach:
// LZ32 + Cabinet + WININET + WINHTTP بيتحمّلوا مع بعض، والتطبيق نفسه مش بيستخدمهم
// (مش ظاهرين في أي فحص baseline). الشرط: 3 من الأربعة اتحمّلوا بالـ loader خلال
// kDllGroupWindowMs (أول تحميل لكل واحدة). لما يتحقق بيتقفل (latched) لحد نهاية
// العملية. ⚠️ بتتغير بين إصدارات Frida، وبعض مكونات ويندوز/AV ممكن تحمّل WININET/
// WINHTTP شرعيًا، فـ Dart بيعتبرها مؤيّد في فئة env بس (محتاجة فئة تانية مستقلة).
// كل الحالة دي بتتلمس جوّه g_dll_notify_lock (نفس قفلنا فوق، مفيش I/O ولا قفل تاني).
constexpr int kDllGroupSize = 4;
constexpr ULONGLONG kDllGroupWindowMs = 1000;
constexpr int kDllGroupMinHits = 3;
const wchar_t* const kDllGroupNames[kDllGroupSize] = {
    L"lz32.dll", L"cabinet.dll", L"wininet.dll", L"winhttp.dll"};
ULONGLONG g_dll_group_tick[kDllGroupSize] = {0, 0, 0, 0};  // أول تحميل لكل واحدة
std::string g_dll_group_hit;  // "lz32+cabinet+wininet" بعد ما الشرط يتحقق (latched)

// 🔒 [بند 5 - حدود الآلية، مش عيب] الكولباك ده بيتنادى *بس* لما Windows loader نفسه
// (LdrLoadDll، عن طريق LoadLibrary/LoadLibraryEx أو الـ import table) يحمّل
// موديول. الـ manual mapping (حقن Frida الافتراضي على ويندوز: بيحجز الذاكرة بنفسه،
// بينسخ الـ sections، بيعمل الـ relocations وحل الـ imports بنفسه) مصمَّم أصلًا
// عشان يتفادى الـ loader بالكامل، فمفيش أي إشعار هيتولّد له *أبدًا* — ده برّه
// نطاق الآلية دي بالتعريف، مش حالة نادرة ولا فحص "فاتها". اللي بيغطي ده:
//   • foreign_thread (DetectForeignThreadStart + عيّنة RIP الحيّة، بند 3)
//   • نمو الذاكرة الخاصة القابلة للتنفيذ (rwx/exec، ScanExecutablePrivate)
// ⛔ متحاولش "تصلّح" الكولباك ده عشان يشوف manual mapping: مفيش حاجة تتصلّح.
//
// ⚠️ بينفذ جوّه loader lock ويندوز: ممنوع تمامًا LoadLibrary/GetModuleHandle
// لأغراض تانية، فتح ملفات، أو أي حاجة ممكن تاخد قفل تاني أو تستنى I/O —
// ده ممكن يسبب deadlock للعملية كلها. الفحص هنا مقارنة سلاسل بس
// (IsTrustedModulePathFast فوق)، وقفل CRITICAL_SECTION بتاعنا إحنا (سريع جدًا،
// مفيش I/O جواه، آمن).
VOID NTAPI DllNotifyCallback(ULONG reason,
                             const MedaadLdrDllNotificationData* data,
                             PVOID context) {
  if (reason != kMedaadLdrDllNotificationReasonLoaded) return;
  const auto* ctx = reinterpret_cast<const DllNotifyContext*>(context);
  if (!ctx || !data || !data->Loaded.FullDllName) return;
  const UNICODE_STRING& us = *data->Loaded.FullDllName;
  if (!us.Buffer || us.Length == 0) return;

  const std::wstring path(us.Buffer, us.Length / sizeof(wchar_t));
  const std::wstring lpath = LowerW(path);
  const std::wstring lname = LowerW(BaseName(path));

  // 🔒 كل القرار جوّه قفلنا إحنا (مفيش I/O): قراءة trusted_markers كانت قبل كده
  // برّه القفل بينما UpdateDllMonitorMarkers بتكتب فيها جواه (data race على
  // vector جوّه loader lock) — دلوقتي القراءة والكتابة تحت نفس القفل.
  ::EnterCriticalSection(&g_dll_notify_lock);
  ++g_dll_notify_total_count;

  // 🔒 [بصمة مجموعة DLLs] مقارنة اسم + GetTickCount64 بس (آمن جوّه loader lock: مفيش
  // تحميل موديولات ولا I/O). بنسجّل أول تحميل لكل DLL من الأربعة، ولما 3 منهم يبقوا
  // جوّه نافذة kDllGroupWindowMs من اللحظة دي بنقفل الإشارة (latched). بنقيّمها في
  // لحظة تحميل أي واحدة من الأربعة بس، فباقي التحميلات مبتكلّفش حاجة.
  if (g_dll_group_hit.empty()) {
    for (int i = 0; i < kDllGroupSize; ++i) {
      if (lname != kDllGroupNames[i]) continue;
      const ULONGLONG gnow = ::GetTickCount64();
      if (g_dll_group_tick[i] == 0) g_dll_group_tick[i] = gnow;
      int hits = 0;
      for (int j = 0; j < kDllGroupSize; ++j) {
        if (g_dll_group_tick[j] != 0 && gnow - g_dll_group_tick[j] <= kDllGroupWindowMs) {
          ++hits;
        }
      }
      if (hits >= kDllGroupMinHits) {
        std::string hit;
        for (int j = 0; j < kDllGroupSize; ++j) {
          if (g_dll_group_tick[j] == 0 || gnow - g_dll_group_tick[j] > kDllGroupWindowMs) {
            continue;
          }
          std::string n = Narrow(kDllGroupNames[j]);
          if (n.size() > 4) n.resize(n.size() - 4);  // بدون ".dll"
          if (!hit.empty()) hit += "+";
          hit += n;
        }
        g_dll_group_hit = hit;
      }
      break;
    }
  }

  bool trusted = false;
  if (IsInTrustedWindowsDir(lpath, ctx->win_dir)) {
    trusted = true;
  } else if (StartsWith(lpath, ctx->app_dir)) {
    // 🔒 [سياسة الثقة] مجلد التطبيق: allowlist المانيفست الموقّع بس.
    switch (g_app_trust_state) {
      case AppTrustState::kLegacy:
        trusted = true;
        break;
      case AppTrustState::kStrict:
        trusted = g_app_allowed.count(lpath.substr(ctx->app_dir.size())) != 0;
        break;
      case AppTrustState::kPending:
        // القايمة لسه ما وصلتش: بنأجّل الحكم (يتقيّم في ConfigureAppDirTrust).
        // لو المؤجّلات زادت عن السقف (غير متوقع) بنعتبره غير موثوق (fail-closed).
        if (g_dll_notify_deferred.size() < kMaxDeferredLoads) {
          g_dll_notify_deferred.push_back(path);
          ::LeaveCriticalSection(&g_dll_notify_lock);
          return;
        }
        break;
    }
  } else {
    for (const std::wstring& t : ctx->trusted_markers) {
      if (lname.find(t) != std::wstring::npos) {
        trusted = true;
        break;
      }
    }
    if (!trusted) {
      // 🔒 استثناء مربوط بالمسار: تساوي كامل للمسار، مش جزء اسم.
      for (const std::wstring& ap : ctx->anchored_paths) {
        if (lpath == ap) {
          trusted = true;
          break;
        }
      }
    }
  }
  if (!trusted) {
    ++g_dll_notify_untrusted_count;
    if (g_dll_notify_untrusted_name.empty()) {
      g_dll_notify_untrusted_name = BaseName(path);
      g_dll_notify_untrusted_path = path;
    }
  }
  ::LeaveCriticalSection(&g_dll_notify_lock);
}

void DoRegisterDllLoadMonitor(const std::vector<std::string>& markers) {
  if (g_dll_notify_registered) return;  // مرة واحدة بس طول عمر العملية
  EnsureDllNotifyLock();

  // الـContext لازم يعيش طول عمر العملية (الكولباك ممكن ينفذ في أي وقت لحد
  // الخروج) — leak مقصود، مش bug.
  auto* ctx = new DllNotifyContext();
  for (const std::string& m : markers) {
    const std::wstring w = LowerW(Widen(m));
    if (!w.empty()) ctx->trusted_markers.push_back(w);
  }
  ctx->app_dir = AppDirLower();
  ctx->win_dir = WindowsDirLower();
  for (const std::wstring& root : ProgramFilesRootsLower()) {
    for (const AnchoredModule& m : kAnchoredModules) {
      ctx->anchored_paths.push_back(root + m.rel_path);
    }
  }
  g_dll_notify_ctx = ctx;

  HMODULE nt = ::GetModuleHandleW(L"ntdll.dll");
  if (!nt) return;  // عمليًا مستحيل، بس fail-open بالتصميم
  auto fn = reinterpret_cast<LdrRegisterDllNotificationFn>(
      ::GetProcAddress(nt, "LdrRegisterDllNotification"));
  if (!fn) return;  // ويندوز قديم جدًا (قبل فيستا تقريبًا): fail-open

  PVOID cookie = nullptr;
  const LONG status = fn(0, &DllNotifyCallback, ctx, &cookie);
  g_dll_notify_registered = (status == 0 /*STATUS_SUCCESS*/);
}

void DoUpdateDllMonitorMarkers(const std::vector<std::string>& markers) {
  if (!g_dll_notify_lock_ready || !g_dll_notify_ctx) return;
  std::vector<std::wstring> wide;
  wide.reserve(markers.size());
  for (const std::string& m : markers) {
    const std::wstring w = LowerW(Widen(m));
    if (!w.empty()) wide.push_back(w);
  }
  ::EnterCriticalSection(&g_dll_notify_lock);
  g_dll_notify_ctx->trusted_markers = std::move(wide);
  ::LeaveCriticalSection(&g_dll_notify_lock);
}

void SnapshotDllNotify(NativeCheckResult* r) {
  r->dll_notify_active = g_dll_notify_registered;
  if (!g_dll_notify_lock_ready) return;
  ::EnterCriticalSection(&g_dll_notify_lock);
  r->dll_notify_untrusted_name = Narrow(g_dll_notify_untrusted_name);
  r->dll_notify_untrusted_path = Narrow(g_dll_notify_untrusted_path);
  r->dll_notify_untrusted_count = g_dll_notify_untrusted_count;
  r->dll_notify_total_count = g_dll_notify_total_count;
  r->dll_group_hit = g_dll_group_hit;
  ::LeaveCriticalSection(&g_dll_notify_lock);
}

// 🔒 [سياسة الثقة] بيحط allowlist مجلد التطبيق (من المانيفست الموقّع) ويقيّم
// التحميلات اللي اتأجّلت قبل وصولها. بيتنادى مرة واحدة من main() (thread واحد،
// برّه الـloader lock، فمسموح بـallocation/عمليات set هنا).
void DoConfigureAppDirTrust(bool strict,
                            const std::vector<std::wstring>& verified_rel_paths) {
  EnsureDllNotifyLock();
  std::set<std::wstring> allowed;
  if (strict) {
    for (const std::wstring& p : verified_rel_paths) {
      std::wstring key = LowerW(p);
      std::replace(key.begin(), key.end(), L'/', L'\\');
      if (!key.empty()) allowed.insert(std::move(key));
    }
  }
  std::vector<std::wstring> deferred;
  bool now_strict = false;
  ::EnterCriticalSection(&g_dll_notify_lock);
  if (g_app_trust_state != AppTrustState::kPending) {  // مرة واحدة بس
    ::LeaveCriticalSection(&g_dll_notify_lock);
    return;
  }
  now_strict = strict && !allowed.empty();
  g_app_allowed.swap(allowed);
  g_app_trust_state = now_strict ? AppTrustState::kStrict : AppTrustState::kLegacy;
  deferred.swap(g_dll_notify_deferred);
  ::LeaveCriticalSection(&g_dll_notify_lock);

  if (!now_strict) return;  // legacy: كل المؤجّلات موثوقة بالتعريف
  const std::wstring app_dir = AppDirLower();
  for (const std::wstring& original : deferred) {
    const std::wstring lp = LowerW(original);
    if (!StartsWith(lp, app_dir)) continue;
    const std::wstring rel_path = lp.substr(app_dir.size());
    ::EnterCriticalSection(&g_dll_notify_lock);
    if (g_app_allowed.count(rel_path) == 0) {
      ++g_dll_notify_untrusted_count;
      if (g_dll_notify_untrusted_name.empty()) {
        g_dll_notify_untrusted_name = BaseName(original);
        g_dll_notify_untrusted_path = original;
      }
    }
    ::LeaveCriticalSection(&g_dll_notify_lock);
  }
}

// ---------------------------------------------------------------------------
// 🔒 [تطوير ٢] العملية الأب — مؤشر إضافي **ضعيف** على وضع spawn (`frida -f`
// بيبقى هو اللي عامل CreateProcess لتطبيقنا، مش أي launcher عادي). ⚠️
// fail-open بالكامل: العملية الأب بتخلص بشكل طبيعي وشائع جدًا (الـshell اللي
// شغّل التطبيق وقفل)، أو ممكن الـPID يتجدد لعملية تانية — في الحالتين دول
// منرجعش حكم إيجابي كاذب، بنعلّم unknown بس.
// ---------------------------------------------------------------------------
struct FullProcessBasicInformation {
  LONG ExitStatus;
  PVOID PebBaseAddress;
  ULONG_PTR AffinityMask;
  ULONG_PTR BasePriority;
  ULONG_PTR UniqueProcessId;
  ULONG_PTR InheritedFromUniqueProcessId;
};

// قايمة ضيّقة **جدًا** ومتعمّدة: أسماء أدوات فريدا نفسها بس — من غير أي
// مفسّر عام (python.exe/node.exe) عشان ما نديش إشارة (حتى مؤيّدة) ضد IDE أو
// سكريبتات شرعية بيشغّلها طالب. كل اسم هنا بيدخل بس كمؤيّد في الدمج النهائي
// (instrumentation_confirmed)، مش حجب مستقل، فالكلفة لو القايمة قصّرت منخفضة.
bool IsSuspiciousParentName(const std::wstring& lower_name) {
  static const wchar_t* kMarkers[] = {
      L"frida.exe",        L"frida-helper-32.exe", L"frida-helper-64.exe",
      L"frida-server.exe", L"frida-portal.exe",
  };
  for (const wchar_t* m : kMarkers) {
    if (lower_name == m) return true;
  }
  return false;
}

// 🔒 [allowlist] الأب المسموح: الشل الأصلي بس (explorer.exe من مجلد ويندوز)
// + نفس الـexe (RelaunchSelf في main.cpp بيشغّل التطبيق من نفسه عند fallback
// الجرافيكس). المقارنة بالمسار الكامل مش بالاسم: أي حد يقدر يسمّي ملفه
// explorer.exe، لكن مجلد ويندوز محمي.
// ⚠️ لو مش قادرين نحسب مسار explorer.exe (GetWindowsDirectoryW فشلت) نرجّع true
// (fail-open) بدل ما نحجب الكل.
// لو هتضيف installer/updater/MSIX بيشغّل التطبيق بعد كده، ضيف مساره هنا.
bool IsAllowedParentPath(const std::wstring& path) {
  wchar_t win[MAX_PATH] = {};
  const UINT wn = ::GetWindowsDirectoryW(win, ARRAYSIZE(win));
  if (wn == 0 || wn >= ARRAYSIZE(win)) return true;  // fail-open
  std::wstring explorer(win, wn);
  if (!explorer.empty() && explorer.back() == L'\\') explorer.pop_back();
  explorer += L"\\explorer.exe";
  const std::wstring lp = LowerW(path);
  if (lp == LowerW(explorer)) return true;

  wchar_t self[MAX_PATH * 2] = {};
  const DWORD sn = ::GetModuleFileNameW(nullptr, self, ARRAYSIZE(self));
  if (sn > 0 && sn < ARRAYSIZE(self) && lp == LowerW(std::wstring(self, sn))) {
    return true;
  }
  return false;
}

ParentProcessInfo ComputeParentProcessInfo() {
  ParentProcessInfo out;
  const auto qip = GetNtQip();
  if (!qip) {
    out.unknown = true;
    return out;
  }

  FullProcessBasicInformation pbi{};
  ULONG ret_len = 0;
  const LONG status = qip(::GetCurrentProcess(), 0 /*ProcessBasicInformation*/,
                           &pbi, sizeof(pbi), &ret_len);
  if (status != 0 /*STATUS_SUCCESS*/ ||
      pbi.InheritedFromUniqueProcessId == 0) {
    out.unknown = true;
    return out;
  }

  const DWORD parent_pid =
      static_cast<DWORD>(pbi.InheritedFromUniqueProcessId);
  HANDLE h =
      ::OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, parent_pid);
  if (!h) {
    // الأب خلص بالفعل أو الـPID اتجدد لعملية تانية — طبيعي جدًا، مش إشارة.
    out.unknown = true;
    return out;
  }

  wchar_t buf[MAX_PATH * 2];
  DWORD n = ARRAYSIZE(buf);
  const bool ok = ::QueryFullProcessImageNameW(h, 0, buf, &n);
  FILETIME pc{}, pe{}, pk{}, pu{};
  const bool have_parent_times = ::GetProcessTimes(h, &pc, &pe, &pk, &pu) != FALSE;
  ::CloseHandle(h);
  if (!ok || n == 0) {
    out.unknown = true;
    return out;
  }

  // 🔒 حماية PID reuse: الأب الحقيقي لازم يكون اتعمل *قبل* عمليتنا. لو الـPID
  // اتعاد استخدامه لعملية أحدث (الأب الأصلي خلص) فالمسار اللي قريناه يخص عملية
  // تانية خالص → unknown (مش بنحكم). ده ضروري في الـallowlist لأن الحكم بقى
  // على "أي حاجة غير explorer" مش على اسم فريدا الضيق.
  FILETIME cc{}, ce{}, ck{}, cu{};
  const bool have_self_times =
      ::GetProcessTimes(::GetCurrentProcess(), &cc, &ce, &ck, &cu) != FALSE;
  if (!have_parent_times || !have_self_times ||
      ::CompareFileTime(&pc, &cc) > 0) {
    out.unknown = true;
    return out;
  }

  const std::wstring path(buf, n);
  const std::wstring name = LowerW(BaseName(path));
  out.name = Narrow(name);
  out.path = Narrow(path);
  out.suspicious = IsSuspiciousParentName(name);
  const bool allowed = IsAllowedParentPath(path);
#if defined(_DEBUG)
  // بناء Debug (flutter run / IDE) أبوه عادةً cmd/dart/IDE، فمش بنحكم عليه.
  // (بنحسب allowed برضه عشان الدالة تفضل مستخدمة وما يطلعش تحذير C4505 مع /WX.)
  (void)allowed;
#else
  out.not_allowed = !allowed;
#endif
  return out;
}

// أول نتيجة *معروفة* (مش unknown) بتتخزّن وتتعاد بعد كده: الأب ممكن يخلص بعد
// الإقلاع، لكن اللي يهمنا مين اللي شغّلنا. PrimeParentProcessInfo() بتتنادى
// في أول main() عشان نلحق الأب قبل ما يخلص.
std::mutex g_parent_mu;
bool g_parent_cached = false;
ParentProcessInfo g_parent_cache;

ParentProcessInfo DoGetParentProcessInfo() {
  std::lock_guard<std::mutex> lk(g_parent_mu);
  if (g_parent_cached) return g_parent_cache;
  const ParentProcessInfo info = ComputeParentProcessInfo();
  if (!info.unknown) {
    g_parent_cache = info;
    g_parent_cached = true;
  }
  return info;
}

// الترتيب = الخطورة (الأكبر هو اللي بيتبلّغ عنه لو لقينا أكتر من thread).
enum ThreadStartKind : int {
  kStartGone = 0,        // الذاكرة اتحرّرت (race) → تجاهل
  kStartImageTrusted = 1,  // MEM_IMAGE موثوق → تجاهل تام
  kStartUnknown = 2,     // VirtualQuery فشل / نوع غير معروف
  kStartMapped = 3,      // MEM_MAPPED
  kStartImageUntrusted = 4,  // MEM_IMAGE غير موثوق أو مسار مجهول
  kStartPrivate = 5,     // MEM_PRIVATE ← توقيع manual mapping
};

struct ThreadStartClass {
  ThreadStartKind kind;
  std::wstring path;  // مسار الملف (MEM_IMAGE بس)
};

ThreadStartClass ClassifyThreadStart(
    UINT_PTR addr, const std::vector<std::wstring>& trusted_markers,
    const std::wstring& app_dir, const std::wstring& win_dir) {
  MEMORY_BASIC_INFORMATION mbi;
  if (::VirtualQuery(reinterpret_cast<LPCVOID>(addr), &mbi, sizeof(mbi)) !=
      sizeof(mbi)) {
    return {kStartUnknown, L""};
  }
  if (mbi.State != MEM_COMMIT) return {kStartGone, L""};
  if (mbi.Type == MEM_PRIVATE) return {kStartPrivate, L""};
  if (mbi.Type == MEM_MAPPED) return {kStartMapped, L""};
  if (mbi.Type != MEM_IMAGE) return {kStartUnknown, L""};

  wchar_t buf[MAX_PATH * 2] = {};
  const DWORD n = ::K32GetMappedFileNameW(
      ::GetCurrentProcess(), reinterpret_cast<LPVOID>(addr), buf,
      ARRAYSIZE(buf));
  std::wstring dos;
  if (n == 0 || n >= ARRAYSIZE(buf) ||
      !NtPathToDosPath(std::wstring(buf, n), &dos)) {
    return {kStartImageUntrusted, L""};  // مش قادرين نتحقق → مش موثوق
  }
  if (IsTrustedModulePath(dos, trusted_markers, app_dir, win_dir)) {
    return {kStartImageTrusted, dos};
  }
  return {kStartImageUntrusted, dos};
}

// 🔒 [المرحلة ٠ - تشخيص] ThreadQuerySetWin32StartAddress محتاجة على الأغلب
// THREAD_QUERY_INFORMATION (مش THREAD_QUERY_LIMITED_INFORMATION بس). لو الـ handle
// ضعيف بيرجع STATUS_ACCESS_DENIED لكل thread والفحص بيتخطّاهم كلهم بصمت
// (وده كان السبب المرجّح لـ foreignThread=- حتى مع وجود threads فريدا بعنوان
// بداية private). بنفتح بالصلاحية الأقوى الأول وبنرجع للأضعف لو اتمنعنا.
HANDLE OpenThreadForStartQuery(DWORD tid) {
  HANDLE h = ::OpenThread(
      THREAD_QUERY_INFORMATION | THREAD_QUERY_LIMITED_INFORMATION, FALSE, tid);
  if (!h) h = ::OpenThread(THREAD_QUERY_LIMITED_INFORMATION, FALSE, tid);
  return h;
}

struct ForeignThreadFinding {
  std::string signal;  // "thread:<hex>:<private|image|mapped|unknown>" أو فاضي
  std::string path;    // مسار الملف لو image
  // 🔒 [تشخيص] عدّادات كل مرحلة + سبب أي early return، بتتكتب في اللوج دايمًا
  // عشان "فاضي" يبقى معناه "فحصنا ومفيش" مش "ما قدرناش نفحص".
  // الصيغة: "t=<threads> self=<n> openFail=<n> qFail=<n>(<first status hex>) noAddr=<n>
  //          inMod=<n> gone=<n> trusted=<n> flagged=<n>" أو "early:<reason>".
  std::string diag;
};

// بيرجّع أخطر thread (بتاع عمليتنا، غير الحالي) بداية تنفيذه برّه أي موديول
// معروف في PEB، بعد تصنيف مصدر الذاكرة (فوق). فاضي = سليم / مقدرناش نحكم
// (fail-open). الصيغة: "thread:<hex>:<kind>".
ForeignThreadFinding DetectForeignThreadStart(
    const std::vector<LoadedModule>& modules,
    const std::vector<std::wstring>& trusted_markers,
    const std::wstring& app_dir, const std::wstring& win_dir) {
  ForeignThreadFinding best;
  const std::vector<ModuleRange> ranges = BuildModuleRanges(modules);
  if (ranges.empty()) {  // مقدرناش نبني النطاقات أصلًا: fail-open (بس بنسجّل)
    best.diag = "early:no_module_ranges";
    return best;
  }

  const auto qit = GetNtQit();
  if (!qit) {
    best.diag = "early:no_NtQueryInformationThread";
    return best;
  }

  HANDLE snap = ::CreateToolhelp32Snapshot(TH32CS_SNAPTHREAD, 0);
  if (snap == INVALID_HANDLE_VALUE) {
    char eb[48];
    std::snprintf(eb, sizeof(eb), "early:toolhelp_fail(%lu)", ::GetLastError());
    best.diag = eb;
    return best;
  }
  int d_total = 0, d_self = 0, d_open_fail = 0, d_q_fail = 0, d_no_addr = 0;
  int d_in_mod = 0, d_gone = 0, d_trusted = 0, d_flagged = 0;
  LONG d_first_status = 0;

  const DWORD pid = ::GetCurrentProcessId();
  const DWORD self_tid = ::GetCurrentThreadId();

  THREADENTRY32 te;
  te.dwSize = sizeof(te);
  ThreadStartKind best_kind = kStartGone;
  // سقف أمان: مفيش عملية طبيعية فيها آلاف الـthreads.
  int guard = 0;
  if (::Thread32First(snap, &te)) {
    do {
      if (++guard > 8192) break;
      if (te.th32OwnerProcessID != pid) continue;
      ++d_total;
      if (te.th32ThreadID == self_tid) {
        ++d_self;
        continue;
      }

      HANDLE th = OpenThreadForStartQuery(te.th32ThreadID);
      if (!th) {  // فشل فتح الهاندل: تجاهل الـthread ده بس (مش حجب) — بس بنعدّه
        ++d_open_fail;
        continue;
      }

      PVOID start_addr = nullptr;
      const LONG status =
          qit(th, 9 /*ThreadQuerySetWin32StartAddress*/, &start_addr,
              sizeof(start_addr), nullptr);
      ::CloseHandle(th);
      if (status != 0 /*STATUS_SUCCESS*/) {
        if (d_q_fail++ == 0) d_first_status = status;
        continue;
      }
      if (!start_addr) {
        ++d_no_addr;
        continue;
      }

      const UINT_PTR addr = reinterpret_cast<UINT_PTR>(start_addr);
      if (AddressInAnyModule(addr, ranges)) {
        ++d_in_mod;
        continue;
      }

      // برّه كل موديولات الـPEB: نحدد مصدر الذاكرة قبل ما نحكم.
      const ThreadStartClass c =
          ClassifyThreadStart(addr, trusted_markers, app_dir, win_dir);
      if (c.kind == kStartGone) {
        ++d_gone;
        continue;
      }
      if (c.kind == kStartImageTrusted) {
        ++d_trusted;
        continue;
      }
      ++d_flagged;
      if (c.kind <= best_kind) continue;

      const char* label = "unknown";
      switch (c.kind) {
        case kStartPrivate: label = "private"; break;
        case kStartImageUntrusted: label = "image"; break;
        case kStartMapped: label = "mapped"; break;
        default: break;
      }
      char buf[40];
      std::snprintf(buf, sizeof(buf), "thread:%llx:%s",
                    static_cast<unsigned long long>(addr), label);
      best.signal = buf;
      best.path = Narrow(c.path);
      best_kind = c.kind;
      if (best_kind == kStartPrivate) break;  // أخطر نوع، مفيش داعي نكمّل
    } while (::Thread32Next(snap, &te));
  }
  ::CloseHandle(snap);
  {
    char db[160];
    std::snprintf(db, sizeof(db),
                  "t=%d self=%d openFail=%d qFail=%d(0x%lX) noAddr=%d inMod=%d "
                  "gone=%d trusted=%d flagged=%d",
                  d_total, d_self, d_open_fail, d_q_fail,
                  static_cast<unsigned long>(d_first_status), d_no_addr,
                  d_in_mod, d_gone, d_trusted, d_flagged);
    best.diag = db;
    // 🔒 [إغلاق ثغرة "الفحص بيتخطّى بصمت"] لو *كل* الـ threads (غير الحالي) فشل
    // فتحها أو الاستعلام عن عنوان بدايتها، الفحص ما فحصش حاجة أصلًا. "فاضي" هنا
    // مش معناه "سليم": بنعلّمها BLIND وDart بيبلّغ عنها (foreign_thread_blind).
    const int checkable = d_total - d_self;
    if (checkable > 0 && (d_open_fail + d_q_fail) >= checkable) {
      best.diag = std::string("BLIND:") + db;
    }
  }
  return best;
}

// ---------------------------------------------------------------------------
// 🔒 [تقوية الـ threads] "latch" لأي thread بدايته المسجّلة في ذاكرة MEM_PRIVATE.
//
// المشكلة: الفحص الدوري بيشتغل كل ~4-7 ثواني، فأي thread حقن بيعيش أقل من كده
// (thread تمهيدي بيحمّل الـ agent وبعدين يخلص) كان بيعدّي من بين الفحوصات. وبعدين
// Dart كان بيطلب نفس العنوان في فحصين متتاليين، يعني الـ thread لازم يعيش >= 3 ثواني.
//
// الحل: thread المراقبة (كل ~1-3.5 ثانية) بينادي DoPollForeignThreadLatch:
//   • لو لقى thread بدايته في MEM_PRIVATE: بيسجّله "pending" مع وقته.
//   • في الفحص اللي بعده (>= kFtlConfirmMinGapMs): لو نفس العنوان لسه thread حي،
//     أو الـ thread خلص بس الذاكرة لسه MEM_COMMIT + MEM_PRIVATE + تنفيذية (كود محقون
//     مش بيتشال) = مؤكَّد. لو الذاكرة اتحرّرت = race عابر، بنرميه.
//   • المؤكَّد "بيتقفل" (latch) لحد نهاية العملية، وRunNativeChecks بيرجّعه حتى لو
//     الـ thread نفسه اختفى. Dart بيعتبره مؤكَّد فورًا (foreign_thread_latched).
// مبيعتمدش على ListModules (PEB walk) عشان ما نعرّضش thread المراقبة لـ race مع الـ
// loader: MEM_PRIVATE بنفسها معناها برّه أي موديول مربوط بملف.
// ---------------------------------------------------------------------------
constexpr ULONGLONG kFtlConfirmMinGapMs = 800;

std::mutex g_ftl_mu;
UINT_PTR g_ftl_pending = 0;
ULONGLONG g_ftl_pending_tick = 0;
UINT_PTR g_ftl_confirmed = 0;

// 🔒 [شبكة أمان - threads في ذاكرة MAPPED تنفيذية] latch *منفصل* تمامًا عن latch الـ
// private فوق. Frida بتبدأ 5 threads (gmain / gdbus / gum-js-loop ...) من نفس العنوان
// جوّه منطقة MEM_MAPPED تنفيذية (~27MB) وبتفضل حيّة طول الجلسة. بنعمل لها latch لوحدها
// ومش بنخلطها مع الـ private عشان ما ترثش الحجب المنفرد: Dart بيستقبلها في حقل مستقل
// (mapped_latched_thread) ومؤيّد بس (مش حاجب لوحده)، والتحكم فيه من
// SecurityPolicy.mappedLatchedThreadEnforced (⚠️ لسه ما اتجرّب على أجهزة فيها WARP/AV).
UINT_PTR g_ftl_m_pending = 0;
ULONGLONG g_ftl_m_pending_tick = 0;
UINT_PTR g_ftl_m_confirmed = 0;

// 🔒 [تسريع تأكيد حاملي الـ handles] المتغيّرين دول كانوا معرَّفين تحت (جنب باقي حالة
// فحص الـ handles). اتنقلوا هنا عشان DoPollForeignThreadLatch تقدر تصفّر
// g_hh_next_tick أول ما الـ thread يتثبّت فتتاخد لقطة handles فورًا بدل ما تستنى
// الفاصل (7 ثواني + حتى 6 عشوائية). g_hh_mu هو نفس القفل اللي بيحمي باقي حالة الفحص.
std::mutex g_hh_mu;
ULONGLONG g_hh_next_tick = 0;

void RequestImmediateHandleHolderSnapshot() {
  std::lock_guard<std::mutex> lk(g_hh_mu);
  g_hh_next_tick = 0;
}

bool IsExecProtectFlag(DWORD p) {
  return (p & (PAGE_EXECUTE | PAGE_EXECUTE_READ | PAGE_EXECUTE_READWRITE |
               PAGE_EXECUTE_WRITECOPY)) != 0;
}

// أول thread (غير الحالي) بدايته في MEM_PRIVATE ومعمول commit، أو 0.
// [mapped_exec_start] (اختياري): بيتملي بأول thread بدايته في MEM_MAPPED *تنفيذية*
// (ومعمول commit)، أو 0. بتتحسب في نفس لقطة الـ threads (من غير لقطة تانية).
// الـ private هو القيمة المرجَّعة (الأولوية له). بنكمّل اللفة بعد ما نلاقيه لحد ما نلاقي
// mapped كمان (لو مطلوب)، وبنقف بدري لو مش مطلوب أو اتلقى خلاص.
UINT_PTR FindPrivateStartThread(UINT_PTR* mapped_exec_start = nullptr) {
  if (mapped_exec_start) *mapped_exec_start = 0;
  const auto qit = GetNtQit();
  if (!qit) return 0;
  HANDLE snap = ::CreateToolhelp32Snapshot(TH32CS_SNAPTHREAD, 0);
  if (snap == INVALID_HANDLE_VALUE) return 0;
  const DWORD pid = ::GetCurrentProcessId();
  const DWORD self_tid = ::GetCurrentThreadId();
  UINT_PTR found = 0;
  THREADENTRY32 te;
  te.dwSize = sizeof(te);
  int guard = 0;
  if (::Thread32First(snap, &te)) {
    do {
      if (++guard > 8192) break;
      if (te.th32OwnerProcessID != pid || te.th32ThreadID == self_tid) continue;
      HANDLE th = OpenThreadForStartQuery(te.th32ThreadID);
      if (!th) continue;
      PVOID start = nullptr;
      const LONG st = qit(th, 9 /*ThreadQuerySetWin32StartAddress*/, &start,
                          sizeof(start), nullptr);
      ::CloseHandle(th);
      if (st != 0 || !start) continue;
      MEMORY_BASIC_INFORMATION mbi;
      if (::VirtualQuery(start, &mbi, sizeof(mbi)) != sizeof(mbi)) continue;
      if (mbi.State != MEM_COMMIT) continue;
      if (mbi.Type == MEM_PRIVATE) {
        if (found == 0) found = reinterpret_cast<UINT_PTR>(start);
        // نكمّل لحد ما نلاقي mapped كمان (لو مطلوب) عشان لفة فيها private ما تبوّظش
        // تتبّع الـ mapped (كان هيبان "مفيش thread حي" غلط ويتأكّد من الذاكرة بس).
        if (!mapped_exec_start || *mapped_exec_start != 0) break;
        continue;
      }
      // 🔒 MEM_MAPPED تنفيذية (مش image): أول واحد بس، والـ private يغلبه.
      if (mapped_exec_start && *mapped_exec_start == 0 &&
          mbi.Type == MEM_MAPPED && IsExecProtectFlag(mbi.Protect)) {
        *mapped_exec_start = reinterpret_cast<UINT_PTR>(start);
      }
    } while (::Thread32Next(snap, &te));
  }
  ::CloseHandle(snap);
  return found;
}

// خطوة latch واحدة (نفس المنطق القديم بالظبط، متعمَّم على نوع الذاكرة [mem_type]):
// بترجّع true لو التثبيت حصل في الخطوة دي بالذات (لأول مرة). لازم g_ftl_mu مقفول.
bool FtlStep(UINT_PTR live, ULONGLONG now, DWORD mem_type, UINT_PTR* pending,
             ULONGLONG* pending_tick, UINT_PTR* confirmed) {
  if (*confirmed != 0) return false;
  if (live != 0) {
    if (*pending == live) {
      if (now - *pending_tick >= kFtlConfirmMinGapMs) {
        *confirmed = live;
        return true;
      }
    } else {
      *pending = live;
      *pending_tick = now;
    }
    return false;
  }
  // مفيش thread حي دلوقتي: لو كان فيه pending، نشوف الكود لسه موجود ولا لأ.
  if (*pending == 0 || now - *pending_tick < kFtlConfirmMinGapMs) return false;
  bool newly = false;
  MEMORY_BASIC_INFORMATION mbi;
  if (::VirtualQuery(reinterpret_cast<LPCVOID>(*pending), &mbi, sizeof(mbi)) ==
          sizeof(mbi) &&
      mbi.State == MEM_COMMIT && mbi.Type == mem_type &&
      IsExecProtectFlag(mbi.Protect)) {
    *confirmed = *pending;
    newly = true;
  }
  *pending = 0;
  return newly;
}

void DoPollForeignThreadLatch() {
  UINT_PTR live_mapped = 0;
  const UINT_PTR live = FindPrivateStartThread(&live_mapped);
  const ULONGLONG now = ::GetTickCount64();
  bool newly_confirmed = false;
  {
    std::lock_guard<std::mutex> lk(g_ftl_mu);
    if (FtlStep(live, now, MEM_PRIVATE, &g_ftl_pending, &g_ftl_pending_tick,
                &g_ftl_confirmed)) {
      newly_confirmed = true;
    }
    if (FtlStep(live_mapped, now, MEM_MAPPED, &g_ftl_m_pending,
                &g_ftl_m_pending_tick, &g_ftl_m_confirmed)) {
      newly_confirmed = true;
    }
  }
  // 🔒 [تسريع] أول ما thread يتثبّت (private أو mapped) نطلب لقطة handles فورية.
  // خارج g_ftl_mu عمدًا (مفيش قفلين متداخلين → مفيش احتمال deadlock).
  // التأكيد بيحتاج نفس العملية في لقطتين، واللقطة الأولى بتكون اتاخدت أصلًا في أول
  // فحص بعد الـ attach، فاللقطة دي هي التانية وبتأكّد في أول دورة للمراقب.
  if (newly_confirmed) RequestImmediateHandleHolderSnapshot();
}

UINT_PTR LatchedForeignThreadAddr() {
  std::lock_guard<std::mutex> lk(g_ftl_mu);
  return g_ftl_confirmed;
}

UINT_PTR LatchedMappedForeignThreadAddr() {
  std::lock_guard<std::mutex> lk(g_ftl_mu);
  return g_ftl_m_confirmed;
}

// ---------------------------------------------------------------------------
// 🔒 [فحص حاملي الـ handles] مين *برّه* عمليتنا فاتح handle علينا بصلاحيات حقن؟
//
// أي أداة حقن/instrumentation (Frida وغيرها) لازم تفتح handle على عمليتنا بصلاحيات
// PROCESS_CREATE_THREAD أو (PROCESS_VM_OPERATION + PROCESS_VM_WRITE) عشان تكتب كود
// وتشغّله. وبتفضل ماسكاه طول الجلسة (في وضع spawn ماسكة handle الـ CreateProcess).
// ده أثر بنيوي مش معتمد على أي اسم: حتى لو الأداة اتعمل لها rename أو اتبنت من جديد.
//
// الطريقة:
//   1) NtQuerySystemInformation(SystemExtendedHandleInformation) = كل الـ handles في النظام.
//   2) بنفتح handle على نفسنا ونلاقيه في اللقطة: ده بيدّينا index نوع "Process"
//      وعنوان كائن عمليتنا في النواة (Object).
//   3) عنوان الكائن موجود (الحالة العادية): أي handle من عملية تانية بنفس الـ Object
//      وبصلاحيات حقن = حامل. بلاش أي استدعاء تاني.
//      عنوان الكائن متصفّر (نسخ ويندوز الأحدث بتخفيه عن غير الأدمن): بنفلتر handles
//      نوع Process بصلاحيات حقن من عمليات تانية، وبنعمل DuplicateHandle لكل واحد
//      ونسأل GetProcessId: لو == عمليتنا يبقى بيشاور علينا (بسقف عدد ووقت).
//   4) بنستبعد: عمليتنا، الأب (ماسك handle الـ CreateProcess طبيعي)، ملفات ويندوز
//      (csrss/svchost...)، مجلد التطبيق، وأسماء القايمة الموثوقة. الباقي = حامل مشبوه.
//   5) التأكيد: نفس العملية في لقطتين متتاليتين (~7-13 ثانية بينهم) = مؤكَّد، فالأدوات
//      العابرة (Installer/Task Manager لحظة) مش بتتعدّ.
// بيشتغل في thread المراقبة (مش في thread الفحص الدوري) لأن اللقطة ممكن توصل MBs.
// مؤيّد بس في Dart (فئة env): مش بيحجب لوحده، لأن AV/EDR وأدوات مساعدة شرعية ممكن
// تفتح handles كده.
// ---------------------------------------------------------------------------
struct HhEntryEx {
  PVOID Object;
  ULONG_PTR UniqueProcessId;
  ULONG_PTR HandleValue;
  ULONG GrantedAccess;
  USHORT CreatorBackTraceIndex;
  USHORT ObjectTypeIndex;
  ULONG HandleAttributes;
  ULONG Reserved;
};

struct HhInfoEx {
  ULONG_PTR NumberOfHandles;
  ULONG_PTR Reserved;
  HhEntryEx Handles[1];
};

typedef LONG(NTAPI* NtQuerySystemInformationFn)(ULONG, PVOID, ULONG, PULONG);

constexpr ULONG kHhSystemExtendedHandleInformation = 0x40;
constexpr LONG kHhStatusInfoLengthMismatch = static_cast<LONG>(0xC0000004L);
constexpr size_t kHhMaxSnapshotBytes = 192u * 1024u * 1024u;
constexpr int kHhMaxDupAttempts = 600;
constexpr ULONGLONG kHhBudgetMs = 250;
constexpr ULONGLONG kHhIntervalMs = 7000;
constexpr ULONGLONG kHhIntervalJitterMs = 6000;

struct HhHolder {
  DWORD pid = 0;
  ULONG access = 0;
  std::string name;  // اسم الملف فقط (lowercase)
};

// (g_hh_mu و g_hh_next_tick معرَّفين فوق، قبل DoPollForeignThreadLatch.)
std::vector<std::wstring> g_hh_trusted;
bool g_hh_have_markers = false;
std::set<DWORD> g_hh_prev;
int g_hh_confirmed = 0;
std::string g_hh_first;
std::string g_hh_info;

// صلاحيات تكفي لحقن كود: إنشاء thread، أو كتابة + عمليات ذاكرة.
bool HhInjectionCapable(ULONG a) {
  if ((a & PROCESS_CREATE_THREAD) != 0) return true;
  const ULONG vm = PROCESS_VM_OPERATION | PROCESS_VM_WRITE;
  return (a & vm) == vm;
}

std::wstring HhProcessPathLower(DWORD pid) {
  HANDLE h = ::OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
  if (!h) return L"";
  wchar_t buf[MAX_PATH * 2] = {};
  DWORD n = ARRAYSIZE(buf);
  std::wstring out;
  if (::QueryFullProcessImageNameW(h, 0, buf, &n) && n > 0 && n < ARRAYSIZE(buf)) {
    out = LowerW(std::wstring(buf, n));
  }
  ::CloseHandle(h);
  return out;
}

DWORD HhParentPid() {
  HANDLE snap = ::CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if (snap == INVALID_HANDLE_VALUE) return 0;
  const DWORD pid = ::GetCurrentProcessId();
  DWORD ppid = 0;
  PROCESSENTRY32W pe;
  pe.dwSize = sizeof(pe);
  if (::Process32FirstW(snap, &pe)) {
    do {
      if (pe.th32ProcessID == pid) {
        ppid = pe.th32ParentProcessID;
        break;
      }
    } while (::Process32NextW(snap, &pe));
  }
  ::CloseHandle(snap);
  return ppid;
}

// بيعمل لقطة واحدة. [holders] = الحاملين المشبوهين (بعد الاستبعاد)، [info] = أرقام
// التشخيص (أو early:<سبب>). بيرمي استثناء (bad_alloc) فاللي بينادي لازم يمسكه.
void ScanHandleHolders(const std::vector<std::wstring>& trusted,
                       std::vector<HhHolder>* holders, std::string* info) {
  const ULONGLONG t0 = ::GetTickCount64();
  HMODULE nt = ::GetModuleHandleW(L"ntdll.dll");
  const auto nqsi = nt ? reinterpret_cast<NtQuerySystemInformationFn>(
                             ::GetProcAddress(nt, "NtQuerySystemInformation"))
                       : nullptr;
  if (!nqsi) {
    *info = "early:no_NtQuerySystemInformation";
    return;
  }
  const DWORD pid = ::GetCurrentProcessId();
  HANDLE self = ::OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
  if (!self) {
    char eb[48];
    std::snprintf(eb, sizeof(eb), "early:open_self(%lu)", ::GetLastError());
    *info = eb;
    return;
  }

  std::vector<BYTE> buf(4u * 1024u * 1024u);
  ULONG ret = 0;
  LONG st = kHhStatusInfoLengthMismatch;
  for (int attempt = 0; attempt < 8; ++attempt) {
    st = nqsi(kHhSystemExtendedHandleInformation, buf.data(),
              static_cast<ULONG>(buf.size()), &ret);
    if (st != kHhStatusInfoLengthMismatch) break;
    const size_t want =
        std::max<size_t>(buf.size() * 2, static_cast<size_t>(ret) + (1u << 20));
    if (want > kHhMaxSnapshotBytes) break;
    buf.resize(want);
  }
  if (st != 0) {
    ::CloseHandle(self);
    char eb[64];
    std::snprintf(eb, sizeof(eb), "early:nt_status=0x%lX",
                  static_cast<unsigned long>(st));
    *info = eb;
    return;
  }

  const HhInfoEx* hi = reinterpret_cast<const HhInfoEx*>(buf.data());
  const size_t header = offsetof(HhInfoEx, Handles);
  size_t n = static_cast<size_t>(hi->NumberOfHandles);
  if (header > buf.size()) n = 0;
  else n = std::min(n, (buf.size() - header) / sizeof(HhEntryEx));

  // handle نفسنا في اللقطة → index نوع Process + عنوان الكائن.
  const HhEntryEx* own = nullptr;
  for (size_t i = 0; i < n; ++i) {
    const HhEntryEx& e = hi->Handles[i];
    if (e.UniqueProcessId == static_cast<ULONG_PTR>(pid) &&
        e.HandleValue == reinterpret_cast<ULONG_PTR>(self)) {
      own = &e;
      break;
    }
  }
  if (!own) {
    ::CloseHandle(self);
    char eb[48];
    std::snprintf(eb, sizeof(eb), "early:self_not_in_snapshot(h=%llu)",
                  static_cast<unsigned long long>(n));
    *info = eb;
    return;
  }
  const USHORT ptype = own->ObjectTypeIndex;
  PVOID const own_obj = own->Object;
  const bool obj_ok = own_obj != nullptr;

  struct Hit {
    DWORD pid;
    ULONG access;
    ULONG_PTR handle;
  };
  std::vector<Hit> matched;
  std::vector<Hit> cands;
  for (size_t i = 0; i < n; ++i) {
    const HhEntryEx& e = hi->Handles[i];
    if (e.ObjectTypeIndex != ptype) continue;
    if (e.UniqueProcessId == static_cast<ULONG_PTR>(pid)) continue;
    if (!HhInjectionCapable(e.GrantedAccess)) continue;
    const Hit h{static_cast<DWORD>(e.UniqueProcessId), e.GrantedAccess,
                e.HandleValue};
    if (obj_ok) {
      if (e.Object == own_obj) matched.push_back(h);
    } else {
      cands.push_back(h);
    }
  }
  ::CloseHandle(self);

  int d_dup_tried = 0, d_dup_ok = 0, d_denied = 0, d_nores = 0;
  bool capped = false;
  if (!obj_ok) {
    std::sort(cands.begin(), cands.end(),
              [](const Hit& a, const Hit& b) { return a.pid < b.pid; });
    DWORD cur_pid = 0;
    HANDLE hp = nullptr;
    bool skip_pid = false;
    for (const Hit& c : cands) {
      if (d_dup_tried >= kHhMaxDupAttempts ||
          ::GetTickCount64() - t0 > kHhBudgetMs) {
        capped = true;
        break;
      }
      if (c.pid != cur_pid) {
        if (hp) ::CloseHandle(hp);
        cur_pid = c.pid;
        skip_pid = false;
        hp = ::OpenProcess(PROCESS_DUP_HANDLE, FALSE, cur_pid);
        if (!hp) {
          skip_pid = true;
          ++d_denied;
        }
      }
      if (skip_pid) continue;
      ++d_dup_tried;
      HANDLE dup = nullptr;
      if (!::DuplicateHandle(hp, reinterpret_cast<HANDLE>(c.handle),
                             ::GetCurrentProcess(), &dup, 0, FALSE,
                             DUPLICATE_SAME_ACCESS) ||
          !dup) {
        continue;
      }
      ++d_dup_ok;
      const DWORD target = ::GetProcessId(dup);
      ::CloseHandle(dup);
      if (target == 0) {
        ++d_nores;
      } else if (target == pid) {
        matched.push_back(c);
      }
    }
    if (hp) ::CloseHandle(hp);
  }

  // دمج حسب العملية (الصلاحيات بتتجمّع) ثم تصنيف.
  std::map<DWORD, ULONG> by_pid;
  for (const Hit& m : matched) by_pid[m.pid] |= m.access;

  const std::wstring app_dir = AppDirLower();
  const std::wstring win_dir = WindowsDirLower();
  const DWORD ppid = HhParentPid();
  int d_parent = 0, d_trusted = 0, d_nopath = 0;
  for (const auto& kv : by_pid) {
    const DWORD hpid = kv.first;
    if (hpid == ppid) {
      ++d_parent;
      continue;
    }
    const std::wstring lpath = HhProcessPathLower(hpid);
    if (lpath.empty()) {  // محمية (PPL) أو خلصت: مقدرناش نحكم
      ++d_nopath;
      continue;
    }
    if (IsInTrustedWindowsDir(lpath, win_dir) || StartsWith(lpath, app_dir)) {
      ++d_trusted;
      continue;
    }
    const std::wstring lname = BaseName(lpath);
    bool marker = false;
    for (const std::wstring& t : trusted) {
      if (!t.empty() && lname.find(t) != std::wstring::npos) {
        marker = true;
        break;
      }
    }
    if (marker) {
      ++d_trusted;
      continue;
    }
    HhHolder h;
    h.pid = hpid;
    h.access = kv.second;
    h.name = Narrow(lname);
    holders->push_back(std::move(h));
  }

  char ib[220];
  std::snprintf(ib, sizeof(ib),
                "h=%llu pt=%u obj=%s cand=%llu dup=%d/%d denied=%d noRes=%d "
                "matched=%llu parent=%d trusted=%d noPath=%d cap=%d ms=%llu",
                static_cast<unsigned long long>(n),
                static_cast<unsigned>(ptype), obj_ok ? "ok" : "hidden",
                static_cast<unsigned long long>(obj_ok ? matched.size()
                                                       : cands.size()),
                d_dup_ok, d_dup_tried, d_denied, d_nores,
                static_cast<unsigned long long>(by_pid.size()), d_parent,
                d_trusted, d_nopath, capped ? 1 : 0,
                static_cast<unsigned long long>(::GetTickCount64() - t0));
  *info = ib;
}

void DoPollHandleHolders() {
  const ULONGLONG now = ::GetTickCount64();
  std::vector<std::wstring> trusted;
  {
    std::lock_guard<std::mutex> lk(g_hh_mu);
    if (!g_hh_have_markers) return;  // لسه ما اتنادش RunNativeChecks (قايمة الثقة ناقصة)
    if (now < g_hh_next_tick) return;
    g_hh_next_tick = now + kHhIntervalMs + ((now * 2654435761ULL) % kHhIntervalJitterMs);
    trusted = g_hh_trusted;
  }

  std::vector<HhHolder> holders;
  std::string info;
  ScanHandleHolders(trusted, &holders, &info);

  std::lock_guard<std::mutex> lk(g_hh_mu);
  std::set<DWORD> cur;
  for (const HhHolder& h : holders) cur.insert(h.pid);
  int confirmed = 0;
  std::string first;
  std::string seen;
  int shown = 0;
  for (const HhHolder& h : holders) {
    char eb[96];
    std::snprintf(eb, sizeof(eb), "%s(%lu):0x%lX", h.name.c_str(),
                  static_cast<unsigned long>(h.pid),
                  static_cast<unsigned long>(h.access));
    if (shown < 3) {
      if (!seen.empty()) seen += ",";
      seen += eb;
      ++shown;
    }
    if (g_hh_prev.count(h.pid) != 0) {
      ++confirmed;
      if (first.empty()) first = eb;
    }
  }
  g_hh_prev = cur;
  g_hh_confirmed = confirmed;
  g_hh_first = first;
  g_hh_info = info + " holders=" + std::to_string(holders.size()) +
              " confirmed=" + std::to_string(confirmed) +
              (seen.empty() ? "" : " cur=[" + seen + "]");
}

void FillHandleHolders(NativeCheckResult* r) {
  std::lock_guard<std::mutex> lk(g_hh_mu);
  r->handle_holders = g_hh_confirmed;
  r->handle_holders_first = g_hh_first;
  r->handle_holders_info = g_hh_info;
}

// ---------------------------------------------------------------------------
// 🔒 [بند 3] تأكيد الـ Foreign Thread بعينة حيّة من RIP/EIP.
//
// DetectForeignThreadStart بيعتمد على ThreadQuerySetWin32StartAddress، وهي قيمة
// *اتسجّلت وقت إنشاء الـ thread*. أداة حقن تقدر تنشئ الـ thread بعنوان بداية شرعي
// (جوّه ntdll/kernel32 مثلًا: CreateRemoteThread(LoadLibrary...)) وتحوّل التنفيذ
// الفعلي لكود في ذاكرة private بعدها، فالـ metadata تفضل "نضيفة". هنا بناخد عيّنة
// حيّة: SuspendThread → GetThreadContext (Rip/Eip) → ResumeThread فورًا، ونقارن
// العنوان الحالي بنطاقات الموديولات.
//
// ⚠️ احتياطات (الـ suspend خطر: لو الـ thread ماسك lock احتاجه thread تاني = تجمّد):
//  1) مفيش أي تخصيص ذاكرة / لوج / GetModuleHandleEx / loader أو heap call بين
//     SuspendThread وResumeThread — بس GetThreadContext (syscall). كل التحليل بعد
//     الـ Resume.
//  2) بنفحص بس threads عنوان بدايتها المسجّل جوّه ntdll/kernel32/kernelbase (ده
//     اللي أدوات الحقن بتزيّفه). أي thread بدايته في موديول تاني بيتسيب: محرك
//     Flutter وVM بتاع Dart وlibmpv وملحقات التطبيق كلها بتبدأ threads من موديولات
//     في مجلد التطبيق، وكود Dart الـAOT نفسه بيتنفّذ من ذاكرة private بشكل شرعي
//     (فـ RIP هناك مش دليل). وكمان تعريفات الجرافيكس/WARP بتشغّل JIT.
//  3) thread الرئيسي (الأقدم إنشاءً = الواجهة) وthread الفحص نفسه مستثنيين دايمًا.
//  4) مرة كل kRipProbeMinGapMs بس (مش في كل فحص دوري)، وبحد أقصى kRipProbeMaxThreads.
//  5) التأكيد هنا في native: نفس منطقة الذاكرة (AllocationBase) لازم تتلقط في
//     عيّنتين متتاليتين (بينهم ~kRipProbeMinGapMs) قبل ما نسمّيها "مؤكَّدة".
// ---------------------------------------------------------------------------
constexpr ULONGLONG kRipProbeMinGapMs = 15000;
constexpr size_t kRipProbeMaxThreads = 16;

std::atomic<ULONGLONG> g_rip_probe_last_tick{0};
std::mutex g_rip_mu;
std::string g_rip_pending;    // أول رصد (لسه ما اتأكدش)
std::string g_rip_confirmed;  // اتأكد في عيّنتين: بيفضل (الكود المحقون مش بيتشال)

ULONGLONG FileTimeToU64(const FILETIME& ft) {
  return (static_cast<ULONGLONG>(ft.dwHighDateTime) << 32) | ft.dwLowDateTime;
}

// عيّنة RIP/EIP. false = مقدرناش (ما نحكمش). بيتجنّب أي تخصيص جوّه نافذة الـsuspend.
bool SampleThreadIp(HANDLE th, UINT_PTR* ip_out) {
#if defined(_M_X64) || defined(__x86_64__) || defined(_M_IX86) || defined(__i386__)
  CONTEXT ctx;
  ZeroMemory(&ctx, sizeof(ctx));
  ctx.ContextFlags = CONTEXT_CONTROL;
  const DWORD prev = ::SuspendThread(th);
  if (prev == static_cast<DWORD>(-1)) return false;
  // ⚠️ من هنا لحد ResumeThread: syscall واحد بس. ممنوع أي نداء بياخد lock.
  const BOOL got = ::GetThreadContext(th, &ctx);
  ::ResumeThread(th);
  if (!got) return false;
  // كان متعمله suspend قبلنا (حد تاني بيتحكم فيه): السياق مش بتاعنا نحكم عليه.
  if (prev != 0) return false;
#if defined(_M_X64) || defined(__x86_64__)
  *ip_out = static_cast<UINT_PTR>(ctx.Rip);
#else
  *ip_out = static_cast<UINT_PTR>(ctx.Eip);
#endif
  return true;
#else
  (void)th;
  (void)ip_out;
  return false;
#endif
}

bool IsCoreSystemModuleName(const std::wstring& lname) {
  return lname == L"ntdll.dll" || lname == L"kernel32.dll" ||
         lname == L"kernelbase.dll";
}

// لقطة واحدة: "rip:<allocation-base hex>:private" لو فيه thread عنوان بدايته المسجّل
// في ntdll/kernel32/kernelbase لكن RIP الحالي في ذاكرة MEM_PRIVATE برّه كل
// الموديولات. فاضي = سليم / مقدرناش نحكم (fail-open).
std::string ProbeLiveThreadIp(const std::vector<LoadedModule>& modules) {
  const std::vector<ModuleRange> all_ranges = BuildModuleRanges(modules);
  if (all_ranges.empty()) return "";

  std::vector<LoadedModule> core;
  for (const LoadedModule& m : modules) {
    if (IsCoreSystemModuleName(LowerW(m.name))) core.push_back(m);
  }
  const std::vector<ModuleRange> core_ranges = BuildModuleRanges(core);
  if (core_ranges.empty()) return "";

  const auto qit = GetNtQit();
  if (!qit) return "";

  HANDLE snap = ::CreateToolhelp32Snapshot(TH32CS_SNAPTHREAD, 0);
  if (snap == INVALID_HANDLE_VALUE) return "";

  struct Candidate {
    DWORD tid;
    UINT_PTR start;
    ULONGLONG created;
  };
  std::vector<Candidate> all;  // كل threads العملية (لتحديد الأقدم = الرئيسي)
  const DWORD pid = ::GetCurrentProcessId();
  const DWORD self_tid = ::GetCurrentThreadId();

  THREADENTRY32 te;
  te.dwSize = sizeof(te);
  int guard = 0;
  if (::Thread32First(snap, &te)) {
    do {
      if (++guard > 8192) break;
      if (te.th32OwnerProcessID != pid) continue;
      HANDLE th = OpenThreadForStartQuery(te.th32ThreadID);
      if (!th) continue;
      PVOID start_addr = nullptr;
      const LONG status = qit(th, 9 /*ThreadQuerySetWin32StartAddress*/,
                              &start_addr, sizeof(start_addr), nullptr);
      FILETIME c{}, e{}, k{}, u{};
      const bool have_times = ::GetThreadTimes(th, &c, &e, &k, &u) != FALSE;
      ::CloseHandle(th);
      if (status != 0 || !start_addr || !have_times) continue;
      all.push_back({te.th32ThreadID, reinterpret_cast<UINT_PTR>(start_addr),
                     FileTimeToU64(c)});
    } while (::Thread32Next(snap, &te));
  }
  ::CloseHandle(snap);
  if (all.empty()) return "";

  // thread الرئيسي (الواجهة + Dart UI) = الأقدم إنشاءً. مستثنى دايمًا.
  DWORD main_tid = 0;
  ULONGLONG oldest = ~0ULL;
  for (const Candidate& c : all) {
    if (c.created < oldest) {
      oldest = c.created;
      main_tid = c.tid;
    }
  }

  std::vector<Candidate> eligible;
  for (const Candidate& c : all) {
    if (c.tid == self_tid || c.tid == main_tid) continue;
    if (!AddressInAnyModule(c.start, core_ranges)) continue;
    eligible.push_back(c);
    if (eligible.size() >= kRipProbeMaxThreads) break;
  }

  for (const Candidate& c : eligible) {
    HANDLE th = ::OpenThread(THREAD_SUSPEND_RESUME | THREAD_GET_CONTEXT |
                                 THREAD_QUERY_LIMITED_INFORMATION,
                             FALSE, c.tid);
    if (!th) continue;  // مقدرناش نفتحه: نتجاهله (مش حجب)
    UINT_PTR ip = 0;
    const bool ok = SampleThreadIp(th, &ip);
    ::CloseHandle(th);
    if (!ok || ip == 0) continue;
    if (AddressInAnyModule(ip, all_ranges)) continue;  // الطبيعي: RIP جوّه موديول

    MEMORY_BASIC_INFORMATION mbi;
    if (::VirtualQuery(reinterpret_cast<LPCVOID>(ip), &mbi, sizeof(mbi)) !=
        sizeof(mbi)) {
      continue;
    }
    // الذاكرة اتحرّرت بين العيّنة والاستعلام (thread بيتقفل...) أو مش MEM_PRIVATE.
    if (mbi.State != MEM_COMMIT || mbi.Type != MEM_PRIVATE) continue;

    char buf[48];
    std::snprintf(buf, sizeof(buf), "rip:%llx:private",
                  static_cast<unsigned long long>(
                      reinterpret_cast<UINT_PTR>(mbi.AllocationBase)));
    return buf;
  }
  return "";
}

// بيتنادى من RunNativeChecks. بيعمل عيّنة جديدة مرة كل kRipProbeMinGapMs بس؛ وبيرجّع
// الحالة الحالية: confirmed (اتلقط في عيّنتين متتاليتين، دايم) وpending (أول رصد).
void SnapshotLiveRip(const std::vector<LoadedModule>& modules,
                     NativeCheckResult* r) {
  const ULONGLONG now = ::GetTickCount64();
  ULONGLONG last = g_rip_probe_last_tick.load();
  const bool due = (last == 0 || now - last >= kRipProbeMinGapMs) &&
                   g_rip_probe_last_tick.compare_exchange_strong(last, now);
  if (due) {
    std::string found;
    try {
      found = ProbeLiveThreadIp(modules);
    } catch (...) {
      // fail-open: أي استثناء (bad_alloc...) = مفيش حكم.
    }
    std::lock_guard<std::mutex> lk(g_rip_mu);
    if (found.empty()) {
      g_rip_pending.clear();
    } else if (found == g_rip_pending) {
      g_rip_confirmed = found;  // نفس المنطقة في عيّنتين → مؤكَّدة
    } else {
      g_rip_pending = found;
    }
  }
  std::lock_guard<std::mutex> lk(g_rip_mu);
  r->live_rip_signal = g_rip_confirmed;
  r->live_rip_pending = g_rip_pending;
}

// ---------------------------------------------------------------------------
// VM
// ---------------------------------------------------------------------------
std::string DetectVmByCpuid() {
#ifdef MEDAAD_HAS_CPUID
  int regs[4] = {0, 0, 0, 0};
  __cpuid(regs, 1);
  const bool hypervisor_present = (static_cast<unsigned>(regs[2]) >> 31) & 1u;
  if (!hypervisor_present) return "";

  __cpuid(regs, 0x40000000);
  char vendor[13];
  std::memcpy(vendor + 0, &regs[1], 4);
  std::memcpy(vendor + 4, &regs[2], 4);
  std::memcpy(vendor + 8, &regs[3], 4);
  vendor[12] = '\0';

  // "Microsoft Hv" عمدًا مش هنا: Core Isolation / VBS / WSL2 بيشغّلوا الجهاز
  // الحقيقي فوق Hyper-V، فاعتباره VM كان هيحظر طلاب أبرياء.
  struct Known {
    const char* vendor;
    const char* label;
  };
  static const Known kKnown[] = {
      {"VMwareVMware", "vmware"},    {"VBoxVBoxVBox", "virtualbox"},
      {"KVMKVMKVM", "kvm"},          {"TCGTCGTCGTCG", "qemu"},
      {"XenVMMXenVMM", "xen"},       {"prl hyperv  ", "parallels"},
      {" lrpepyh vr", "parallels"},  {"bhyve bhyve ", "bhyve"},
      {"ACRNACRNACRN", "acrn"},
  };
  for (const Known& k : kKnown) {
    if (std::strncmp(vendor, k.vendor, std::strlen(k.vendor)) == 0) {
      return std::string("cpuid:") + k.label;
    }
  }
#endif
  return "";
}

std::string DetectVmByGpuName() {
  static const char* kMarkers[] = {"vmware", "virtualbox", "vbox", "qxl",
                                   "red hat", "virtio", "parallels", "bochs",
                                   "cirrus"};
  for (DWORD i = 0; i < 16; ++i) {
    DISPLAY_DEVICEW dd;
    ZeroMemory(&dd, sizeof(dd));
    dd.cb = sizeof(dd);
    if (!::EnumDisplayDevicesW(nullptr, i, &dd, 0)) break;
    const std::string name = LowerA(Narrow(dd.DeviceString));
    for (const char* m : kMarkers) {
      if (name.find(m) != std::string::npos) return std::string("gpu:") + m;
    }
  }
  return "";
}

// ---------------------------------------------------------------------------
// SHA-256 (CNG، one-shot) — للبصمة. مفيش بيانات خام بتطلع من هنا.
// ---------------------------------------------------------------------------
std::string Sha256Hex16(const std::string& data) {
  unsigned char hash[32];
  if (!BCRYPT_SUCCESS(::BCryptHash(
          BCRYPT_SHA256_ALG_HANDLE, nullptr, 0,
          reinterpret_cast<PUCHAR>(const_cast<char*>(data.data())),
          static_cast<ULONG>(data.size()), hash, sizeof(hash)))) {
    return "";
  }
  static const char* kHex = "0123456789abcdef";
  std::string out;
  for (int i = 0; i < 16; ++i) {  // أول 16 بايت = 32 حرف hex
    out.push_back(kHex[hash[i] >> 4]);
    out.push_back(kHex[hash[i] & 0xF]);
  }
  return out;
}

std::string ReadMachineGuid() {
  wchar_t buf[128] = {};
  DWORD size = sizeof(buf);
  if (::RegGetValueW(HKEY_LOCAL_MACHINE, L"SOFTWARE\\Microsoft\\Cryptography",
                     L"MachineGuid", RRF_RT_REG_SZ | RRF_SUBKEY_WOW64_64KEY,
                     nullptr, buf, &size) != ERROR_SUCCESS) {
    return "";
  }
  return Narrow(buf);
}

bool AllSame(const unsigned char* p, size_t n, unsigned char v) {
  for (size_t i = 0; i < n; ++i) {
    if (p[i] != v) return false;
  }
  return true;
}

// SMBIOS Type 1 (System Information) UUID من جدول الـ firmware.
std::string ReadSmbiosUuid() {
  const DWORD sig = 'RSMB';
  const UINT size = ::GetSystemFirmwareTable(sig, 0, nullptr, 0);
  if (size < 8 || size > (4u << 20)) return "";
  std::vector<BYTE> buf(size);
  if (::GetSystemFirmwareTable(sig, 0, buf.data(), size) != size) return "";

  // RawSMBIOSData: 4 بايت (Used20CallingMethod, Major, Minor, DmiRevision) +
  // DWORD Length + البيانات.
  DWORD length = 0;
  std::memcpy(&length, buf.data() + 4, sizeof(length));
  const size_t data_start = 8;
  if (length == 0 || data_start + length > buf.size()) return "";
  const BYTE* data = buf.data() + data_start;

  size_t pos = 0;
  while (pos + 4 <= length) {
    const BYTE type = data[pos];
    const BYTE formatted_len = data[pos + 1];
    if (formatted_len < 4 || pos + formatted_len > length) break;

    if (type == 1 && formatted_len >= 24) {  // UUID عند offset 8 (16 بايت)
      const BYTE* uuid = data + pos + 8;
      if (AllSame(uuid, 16, 0x00) || AllSame(uuid, 16, 0xFF)) return "";
      static const char* kHex = "0123456789abcdef";
      std::string s;
      for (int i = 0; i < 16; ++i) {
        s.push_back(kHex[uuid[i] >> 4]);
        s.push_back(kHex[uuid[i] & 0xF]);
      }
      return s;
    }
    if (type == 127) break;  // End-of-table

    // نعدّي القسم المنسّق ثم نصوصه (تنتهي بـ NUL مزدوج).
    size_t next = pos + formatted_len;
    while (next + 1 < length && !(data[next] == 0 && data[next + 1] == 0)) ++next;
    pos = next + 2;
  }
  return "";
}

// رقم تسلسلي لقرص النظام الأول — فتح الجهاز بصلاحية 0 (استعلام فقط) بيشتغل من
// غير أدمن.
std::string ReadDiskSerial() {
  HANDLE h = ::CreateFileW(L"\\\\.\\PhysicalDrive0", 0,
                           FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr,
                           OPEN_EXISTING, 0, nullptr);
  if (h == INVALID_HANDLE_VALUE) return "";

  STORAGE_PROPERTY_QUERY query;
  ZeroMemory(&query, sizeof(query));
  query.PropertyId = StorageDeviceProperty;
  query.QueryType = PropertyStandardQuery;

  std::vector<BYTE> buf(2048);
  DWORD returned = 0;
  std::string serial;
  if (::DeviceIoControl(h, IOCTL_STORAGE_QUERY_PROPERTY, &query, sizeof(query),
                        buf.data(), static_cast<DWORD>(buf.size()), &returned,
                        nullptr) &&
      returned >= sizeof(STORAGE_DEVICE_DESCRIPTOR)) {
    const auto* desc = reinterpret_cast<const STORAGE_DEVICE_DESCRIPTOR*>(buf.data());
    if (desc->SerialNumberOffset > 0 && desc->SerialNumberOffset < returned) {
      const char* s = reinterpret_cast<const char*>(buf.data()) +
                      desc->SerialNumberOffset;
      const size_t max_len = returned - desc->SerialNumberOffset;
      serial.assign(s, strnlen(s, max_len));
    }
  }
  ::CloseHandle(h);

  // تنضيف: مسافات من الأطراف.
  const size_t b = serial.find_first_not_of(" \t\r\n");
  if (b == std::string::npos) return "";
  const size_t e = serial.find_last_not_of(" \t\r\n");
  return serial.substr(b, e - b + 1);
}

}  // namespace

// ---------------------------------------------------------------------------
// الواجهة العامة
// ---------------------------------------------------------------------------
void RegisterDllLoadMonitor(const std::vector<std::string>& trusted_name_markers) {
  DoRegisterDllLoadMonitor(trusted_name_markers);
}

void UpdateDllMonitorMarkers(const std::vector<std::string>& trusted_name_markers) {
  DoUpdateDllMonitorMarkers(trusted_name_markers);
}

void ConfigureAppDirTrust(bool strict,
                          const std::vector<std::wstring>& verified_rel_paths) {
  DoConfigureAppDirTrust(strict, verified_rel_paths);
}

void StartHookWatchdog() { DoStartHookWatchdog(); }

void PollHandleHolders() {
  try {
    DoPollHandleHolders();
  } catch (...) {
    // fail-open: أي استثناء (bad_alloc على لقطة كبيرة...) = مفيش حكم.
  }
}

void PollForeignThreadLatch() {
  try {
    DoPollForeignThreadLatch();
  } catch (...) {
    // fail-open: أي استثناء = مفيش حكم.
  }
}

void SetHookEnforced(bool enforced) { g_hook_enforced.store(enforced); }

bool HookGateAllowsSecret() { return DoHookGateAllowsSecret(); }

ParentProcessInfo GetParentProcessInfo() { return DoGetParentProcessInfo(); }

void PrimeParentProcessInfo() { (void)DoGetParentProcessInfo(); }

void SetHookLatchNotifier(void (*notifier)()) {
  g_hook_notifier.store(notifier);
}

ExecPrivateCounts QuickScanExecutablePrivate() {
  // نفس ScanExecutablePrivate بالظبط (مصدر واحد للعدّ، فأرقام الـ timer السريع
  // والفحص الدوري قابلة للمقارنة مع نفس الـ baseline في Dart).
  NativeCheckResult r;
  ScanExecutablePrivate(&r);
  ExecPrivateCounts out;
  out.exec_regions = r.exec_private_regions;
  out.rwx_regions = r.rwx_private_regions;
  out.rwx_kb = r.rwx_private_kb;
  return out;
}

NativeCheckResult RunNativeChecks(
    const std::vector<std::string>& trusted_name_markers) {
  NativeCheckResult r;

  const std::string dbg = DetectDebugger();
  if (!dbg.empty()) {
    r.debugger = true;
    r.debugger_signal = dbg;
  }

  std::vector<std::wstring> trusted;
  trusted.reserve(trusted_name_markers.size());
  for (const std::string& m : trusted_name_markers) {
    const std::wstring w = LowerW(Widen(m));
    if (!w.empty()) trusted.push_back(w);
  }

  const std::wstring app_dir = AppDirLower();
  const std::wstring win_dir = WindowsDirLower();

  {  // قايمة الثقة لفحص حاملي الـ handles (بيشتغل في thread المراقبة)
    std::lock_guard<std::mutex> lk(g_hh_mu);
    g_hh_trusted = trusted;
    g_hh_have_markers = true;
  }

  const std::vector<LoadedModule> modules = ListModules();
  r.module_count = static_cast<int>(modules.size());

  for (const LoadedModule& m : modules) {
    const std::wstring lname = LowerW(m.name);

    if (!r.frida && (lname.find(L"frida-agent") != std::wstring::npos ||
                     lname.find(L"frida-gadget") != std::wstring::npos ||
                     lname.find(L"frida-helper") != std::wstring::npos)) {
      r.frida = true;
      r.frida_module = Narrow(m.name);
    }

    if (r.untrusted_name.empty() && !m.path.empty()) {
      // 🔒 [المرحلة 2 - ١] نفس منطق الثقة المشترك (راجع IsTrustedModulePath).
      if (!IsTrustedModulePath(m.path, trusted, app_dir, win_dir)) {
        r.untrusted_name = Narrow(m.name);
        r.untrusted_path = Narrow(m.path);
      }
    }
  }

  std::string vm = DetectVmByCpuid();
  if (vm.empty()) vm = DetectVmByGpuName();
  r.vm_signal = vm;

  // 🔒 [المرحلة 2 - ٢ و٣]
  {
    const HookScan hs = DetectApiHooks();
    r.hook_signal = hs.critical;
    r.hook_info = hs.info;
    r.hook_signal_owners = hs.critical_owners;
    r.hook_info_owners = hs.info_owners;
    // أي hook حرج اتشاف هنا بيدخل الـ latch برضه (تاريخ واحد للمصدرين).
    // notify=false: Dart جوّه الفحص الدوري دلوقتي وهياخد hookSignal في نفس النتيجة.
    if (!hs.critical.empty()) {
      LatchHook(hs.critical, hs.critical_owners, /*notify=*/false);
    }
  }
  SnapshotHookWatchdog(&r);
  ScanExecutablePrivate(&r);

  // 🔒 [إضافة] thread بعنوان بداية برّه أي موديول معروف (كود manual-mapped،
  // زي حقن Frida الافتراضي). مستقل عن توقيت أول فحص عكس فحص RWX فوق.
  {
    const ForeignThreadFinding ft =
        DetectForeignThreadStart(modules, trusted, app_dir, win_dir);
    r.foreign_thread_signal = ft.signal;
    r.foreign_thread_path = ft.path;
    r.foreign_thread_diag = ft.diag;

    // 🔒 [تقوية الـ threads] نحدّث الـ latch من هنا كمان، ولو فيه thread private-start
    // مؤكَّد (حتى لو اختفى) بنرجّعه بدل "مفيش". راجع DoPollForeignThreadLatch.
    try {
      DoPollForeignThreadLatch();
    } catch (...) {
      // fail-open
    }
    const UINT_PTR latched_addr = LatchedForeignThreadAddr();
    if (latched_addr != 0) {
      char lb[40];
      std::snprintf(lb, sizeof(lb), "thread:%llx:private",
                    static_cast<unsigned long long>(latched_addr));
      const std::string lat = lb;
      const bool cur_private =
          ft.signal.size() > 8 &&
          ft.signal.compare(ft.signal.size() - 8, 8, ":private") == 0;
      if (!cur_private || ft.signal == lat) {
        r.foreign_thread_signal = lat;
        if (!cur_private) r.foreign_thread_path.clear();
        r.foreign_thread_latched = true;
      }
      r.foreign_thread_diag += std::string(" latch=") + (lb + 7);
    }

    // 🔒 [شبكة أمان] latch الـ threads اللي بدايتها في MEM_MAPPED تنفيذية. حقل مستقل
    // (مش بيكتب فوق foreign_thread_signal) عشان ما يرثش الحجب المنفرد بتاع private
    // ولا يغيّر مسار التأكيد الحالي. Dart بيعامله مؤيّد (فئة threads) مش حاجب لوحده.
    const UINT_PTR latched_mapped = LatchedMappedForeignThreadAddr();
    if (latched_mapped != 0) {
      char mb[40];
      std::snprintf(mb, sizeof(mb), "thread:%llx:mapped",
                    static_cast<unsigned long long>(latched_mapped));
      r.mapped_latched_thread = mb;
      r.foreign_thread_diag += std::string(" mlatch=") + (mb + 7);
    }
  }

  // 🔒 [الفحوصات البنيوية] مستقلة عن الأسماء: ذاكرة تنفيذية غير مربوطة بملف،
  // PE في ذاكرة مش image، hooks على كل exports، سلامة .text، + أسماء/pipes كمؤيّد.
  // بتتنفّذ في thread مراقبة خاص (structural_checks.cpp) + لقطة سريعة من هنا
  // (مكان وتوقيت تاني). راجع structural_checks.h.
  FillStructuralResult(&r);

  // 🔒 [فحص حاملي الـ handles] آخر نتيجة من thread المراقبة (PollHandleHolders).
  FillHandleHolders(&r);

  // 🔒 [بند 3] عيّنة حيّة من RIP/EIP لـ threads بدايتها المسجّلة "نضيفة" (راجع
  // ProbeLiveThreadIp). مرة كل ~15 ثانية بس؛ باقي الفحوصات الدورية بترجّع آخر حالة.
  SnapshotLiveRip(modules, &r);

  // 🔒 [تطوير ١] لقطة من حالة الإشعار الفوري (مسجّل من أول main()، راجع
  // RegisterDllLoadMonitor). مستقل تمامًا عن ListModules() فوق.
  SnapshotDllNotify(&r);

  // 🔒 [تطوير ٢] العملية الأب — إشارة مؤيّدة بس (راجع التعليق في الهيدر).
  {
    const ParentProcessInfo pp = GetParentProcessInfo();
    r.parent_process_name = pp.name;
    r.parent_process_path = pp.path;
    r.parent_process_suspicious = pp.suspicious;
    r.parent_process_unknown = pp.unknown;
    r.parent_process_not_allowed = pp.not_allowed;
  }

  return r;
}

HardwareFingerprint GetHardwareFingerprint(bool include_disk) {
  HardwareFingerprint fp;
  // ملح ثابت: يمنع مقارنة الـ hash بجداول جاهزة لقيم معروفة، وبيفصل مجالنا عن أي
  // استخدام تاني. (مش سر — الهدف عدم كشف القيمة الخام للسيرفر).
  const std::string guid = ReadMachineGuid();
  const std::string uuid = ReadSmbiosUuid();
  const std::string disk = include_disk ? ReadDiskSerial() : std::string();

  if (!guid.empty()) fp.machine_guid = Sha256Hex16("medaad-fp-v1|guid|" + guid);
  if (!uuid.empty()) fp.smbios_uuid = Sha256Hex16("medaad-fp-v1|uuid|" + uuid);
  if (!disk.empty()) fp.disk_serial = Sha256Hex16("medaad-fp-v1|disk|" + disk);

  if (!guid.empty() || !uuid.empty() || !disk.empty()) {
    fp.composite =
        Sha256Hex16("medaad-fp-v1|all|" + guid + "|" + uuid + "|" + disk);
  }
  return fp;
}
