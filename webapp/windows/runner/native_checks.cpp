#include "native_checks.h"

#include <windows.h>
#include <bcrypt.h>
#include <winioctl.h>
#include <winternl.h>

#include <algorithm>
#include <cstring>
#include <cwctype>
#include <string>
#include <vector>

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
    out.push_back(std::move(m));
    cur = cur->Flink;
  }
  return out;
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
      const std::wstring lpath = LowerW(m.path);
      if (StartsWith(lpath, app_dir) || StartsWith(lpath, win_dir)) continue;
      bool allowed = false;
      for (const std::wstring& t : trusted) {
        if (lname.find(t) != std::wstring::npos) {
          allowed = true;
          break;
        }
      }
      if (!allowed) {
        r.untrusted_name = Narrow(m.name);
        r.untrusted_path = Narrow(m.path);
      }
    }
  }

  std::string vm = DetectVmByCpuid();
  if (vm.empty()) vm = DetectVmByGpuName();
  r.vm_signal = vm;
  return r;
}

HardwareFingerprint GetHardwareFingerprint() {
  HardwareFingerprint fp;
  // ملح ثابت: يمنع مقارنة الـ hash بجداول جاهزة لقيم معروفة، وبيفصل مجالنا عن أي
  // استخدام تاني. (مش سر — الهدف عدم كشف القيمة الخام للسيرفر).
  const std::string guid = ReadMachineGuid();
  const std::string uuid = ReadSmbiosUuid();
  const std::string disk = ReadDiskSerial();

  if (!guid.empty()) fp.machine_guid = Sha256Hex16("medaad-fp-v1|guid|" + guid);
  if (!uuid.empty()) fp.smbios_uuid = Sha256Hex16("medaad-fp-v1|uuid|" + uuid);
  if (!disk.empty()) fp.disk_serial = Sha256Hex16("medaad-fp-v1|disk|" + disk);

  if (!guid.empty() || !uuid.empty() || !disk.empty()) {
    fp.composite =
        Sha256Hex16("medaad-fp-v1|all|" + guid + "|" + uuid + "|" + disk);
  }
  return fp;
}
