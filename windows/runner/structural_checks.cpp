#include "structural_checks.h"

#include "native_checks.h"

#include <windows.h>
#include <psapi.h>
#include <tlhelp32.h>

#include <algorithm>
#include <atomic>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <cwctype>
#include <map>
#include <mutex>
#include <random>
#include <set>
#include <string>
#include <utility>
#include <vector>

// ---------------------------------------------------------------------------
// 🔒 فحوصات بنيوية (راجع structural_checks.h للفكرة العامة).
//
// قواعد الكود هنا:
//  • كل قراءة ذاكرة من مصدر مش مضمون (ذاكرة موديول، view لملف) بتعدّي على
//    SafeCopy (SEH) عشان صفحة تالفة / خطأ I/O ما يوقّعش التطبيق.
//  • مفيش أي تعديل على حالة العملية، ولا suspend لأي thread (عكس live-RIP).
//  • أي فشل (ملف مش موجود، إصدار مش مطابق...) = تخطّي + سطر تشخيص، مش حجب.
// ---------------------------------------------------------------------------

namespace {

// ── أدوات ──────────────────────────────────────────────────────────────────

bool SafeCopy(void* dst, const void* src, size_t n) {
#if defined(_MSC_VER)
  __try {
    std::memcpy(dst, src, n);
    return true;
  } __except (EXCEPTION_EXECUTE_HANDLER) {
    return false;
  }
#else
  std::memcpy(dst, src, n);
  return true;
#endif
}

std::string Narrow(const std::wstring& w) {
  if (w.empty()) return std::string();
  const int n = ::WideCharToMultiByte(CP_UTF8, 0, w.data(),
                                      static_cast<int>(w.size()), nullptr, 0,
                                      nullptr, nullptr);
  if (n <= 0) return std::string();
  std::string out(static_cast<size_t>(n), '\0');
  ::WideCharToMultiByte(CP_UTF8, 0, w.data(), static_cast<int>(w.size()),
                        &out[0], n, nullptr, nullptr);
  return out;
}

std::wstring LowerW(std::wstring s) {
  for (wchar_t& c : s) c = static_cast<wchar_t>(std::towlower(c));
  return s;
}

std::string HexU64(unsigned long long v) {
  char b[24];
  std::snprintf(b, sizeof(b), "%llx", v);
  return b;
}

// 🩺 بايتات للتشخيص ("48b8..."): بتتبعت مع بلاغات export_hooks_info/text_mismatch
// عشان نفرّق hook بتاع AV/EDR عن patch من الـ loader عن تعديل حقيقي.
std::string HexBytes(const BYTE* p, size_t n) {
  static const char kHex[] = "0123456789abcdef";
  std::string out;
  out.reserve(n * 2);
  for (size_t i = 0; i < n; ++i) {
    out.push_back(kHex[p[i] >> 4]);
    out.push_back(kHex[p[i] & 0xF]);
  }
  return out;
}

// 🩺 اسم الموديول اللي العنوان ده جواه (basename بس، مفيش مسارات) أو "unmapped".
std::string ModuleNameFromAddr(uintptr_t addr) {
  HMODULE hm = nullptr;
  if (!::GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS |
                                GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                            reinterpret_cast<LPCWSTR>(addr), &hm) ||
      !hm) {
    return "unmapped";
  }
  wchar_t buf[MAX_PATH] = {};
  const DWORD len = ::GetModuleFileNameW(hm, buf, MAX_PATH);
  if (len == 0 || len >= MAX_PATH) return "unknown";
  const std::wstring p(buf, len);
  const size_t slash = p.find_last_of(L"\\/");
  return Narrow(slash == std::wstring::npos ? p : p.substr(slash + 1));
}

bool IsExecProt(DWORD protect) {
  const DWORD p = protect & 0xFF;
  return p == PAGE_EXECUTE || p == PAGE_EXECUTE_READ ||
         p == PAGE_EXECUTE_READWRITE || p == PAGE_EXECUTE_WRITECOPY;
}

bool IsReadableProt(DWORD protect) {
  if (protect & PAGE_GUARD) return false;
  const DWORD p = protect & 0xFF;
  return p == PAGE_READONLY || p == PAGE_READWRITE || p == PAGE_WRITECOPY ||
         p == PAGE_EXECUTE_READ || p == PAGE_EXECUTE_READWRITE ||
         p == PAGE_EXECUTE_WRITECOPY;
}

std::wstring AppDirLower() {
  wchar_t buf[MAX_PATH * 2] = {};
  const DWORD n = ::GetModuleFileNameW(nullptr, buf, ARRAYSIZE(buf));
  if (n == 0 || n >= ARRAYSIZE(buf)) return std::wstring();
  std::wstring p(buf, n);
  const size_t slash = p.find_last_of(L"\\/");
  if (slash == std::wstring::npos) return std::wstring();
  return LowerW(p.substr(0, slash + 1));
}

std::wstring SystemDir() {
  wchar_t buf[MAX_PATH] = {};
  const UINT n = ::GetSystemDirectoryW(buf, ARRAYSIZE(buf));
  if (n == 0 || n >= ARRAYSIZE(buf)) return std::wstring();
  return std::wstring(buf, n);
}

std::string JoinLimited(const std::set<std::string>& items, size_t max_shown) {
  std::string out;
  size_t shown = 0;
  for (const std::string& s : items) {
    if (shown < max_shown) {
      if (!out.empty()) out += ',';
      out += s;
    }
    ++shown;
  }
  if (shown > max_shown) out += ",+" + std::to_string(shown - max_shown);
  return out;
}

// ── حالة مشتركة بين thread المراقبة ومن يقرا اللقطة ────────────────────────

struct State {
  // ذاكرة (القيم peak: بتفضل لحد آخر التشغيل عشان كود بيتحمّل ويتشال بسرعة)
  int nonimage_exec_allocs = 0;  // آخر قيمة (private + mapped)
  int nonimage_exec_kb = 0;
  int mapped_exec_allocs = 0;    // peak
  int mapped_exec_kb = 0;        // peak
  int pe_nonimage_exec = 0;      // peak
  std::string pe_first;
  // مؤيّدين
  int name_hits = 0;  // peak
  std::string name_first;
  int pipes = 0;  // peak
  // تعديل كود
  std::set<std::string> export_hooks;  // latched "mod!func"
  int export_info = 0;                 // آخر قيمة
  std::string export_diag;
  std::string export_info_detail;       // 🩺 أول 3 exports "info" (اسم + بايتات + وجهة)
  std::set<std::string> text_mismatch;  // latched "module:+0xPAGE"
  std::map<std::string, std::string> text_detail;  // 🩺 key -> rva/ndiff/mem/disk
  std::string text_diag;
  // صحة المراقب
  bool active = false;
  int cycles = 0;
};

std::mutex g_mu;
State g_state;
std::atomic<int> g_beat{0};
std::atomic<bool> g_started{false};

// positive control

// ── ١+٢) ذاكرة تنفيذية غير مربوطة بملف + PE فيها ───────────────────────────

bool LooksLikePeAtBase(const void* base) {
  MEMORY_BASIC_INFORMATION mbi;
  if (::VirtualQuery(base, &mbi, sizeof(mbi)) != sizeof(mbi)) return false;
  if (mbi.State != MEM_COMMIT || !IsReadableProt(mbi.Protect)) return false;
  BYTE hdr[0x40];
  if (!SafeCopy(hdr, base, sizeof(hdr))) return false;
  if (hdr[0] != 'M' || hdr[1] != 'Z') return false;
  LONG lfanew = 0;
  std::memcpy(&lfanew, hdr + 0x3C, sizeof(lfanew));
  if (lfanew < 0x40 || lfanew > 0x800) return false;
  const uintptr_t region_end =
      reinterpret_cast<uintptr_t>(mbi.BaseAddress) + mbi.RegionSize;
  const uintptr_t sig_at = reinterpret_cast<uintptr_t>(base) + lfanew;
  if (sig_at + 4 > region_end) return false;
  BYTE sig[4];
  if (!SafeCopy(sig, reinterpret_cast<const void*>(sig_at), sizeof(sig))) {
    return false;
  }
  return sig[0] == 'P' && sig[1] == 'E' && sig[2] == 0 && sig[3] == 0;
}

struct MemStats {
  int allocs = 0;
  int kb = 0;
  int mapped_allocs = 0;
  int mapped_kb = 0;
  int pe = 0;
  std::string pe_first;
};

MemStats ScanNonImageExec() {
  MemStats st;
  SYSTEM_INFO si;
  ::GetSystemInfo(&si);
  const BYTE* addr = static_cast<const BYTE*>(si.lpMinimumApplicationAddress);
  const BYTE* const max_addr =
      static_cast<const BYTE*>(si.lpMaximumApplicationAddress);
  const void* last_alloc = nullptr;
  unsigned long long bytes = 0, mapped_bytes = 0;
  MEMORY_BASIC_INFORMATION mbi;
  for (int guard = 0; addr < max_addr && guard < 200000; ++guard) {
    if (::VirtualQuery(addr, &mbi, sizeof(mbi)) != sizeof(mbi)) break;
    const bool is_private = mbi.Type == MEM_PRIVATE;
    const bool is_mapped = mbi.Type == MEM_MAPPED;
    if (mbi.State == MEM_COMMIT && (is_private || is_mapped) &&
        IsExecProt(mbi.Protect)) {
      bytes += mbi.RegionSize;
      if (is_mapped) mapped_bytes += mbi.RegionSize;
      if (mbi.AllocationBase != last_alloc) {
        last_alloc = mbi.AllocationBase;
        ++st.allocs;
        if (is_mapped) ++st.mapped_allocs;
        if (LooksLikePeAtBase(mbi.AllocationBase)) {
          ++st.pe;
          if (st.pe_first.empty()) {
            st.pe_first =
                HexU64(reinterpret_cast<unsigned long long>(mbi.AllocationBase)) +
                (is_mapped ? ":mapped" : ":private");
          }
        }
      }
    }
    const BYTE* next = static_cast<const BYTE*>(mbi.BaseAddress) + mbi.RegionSize;
    if (next <= addr) break;
    addr = next;
  }
  st.kb = static_cast<int>(std::min<unsigned long long>(bytes / 1024, 2000000000ULL));
  st.mapped_kb =
      static_cast<int>(std::min<unsigned long long>(mapped_bytes / 1024, 2000000000ULL));
  return st;
}

// ── ٥) مؤيّدين: أسماء threads + pipes ─────────────────────────────────────

typedef HRESULT(WINAPI* GetThreadDescriptionFn)(HANDLE, PWSTR*);

bool IsFridaLikeThreadName(const std::wstring& n) {
  if (n.empty()) return false;
  if (n == L"gum-js-loop" || n == L"gmain" || n == L"gdbus" ||
      n == L"pool-spawner") {
    return true;
  }
  if (n.rfind(L"frida", 0) == 0) return true;
  if (n.rfind(L"pool-", 0) == 0 && n.size() > 5) {
    for (size_t i = 5; i < n.size(); ++i) {
      if (n[i] < L'0' || n[i] > L'9') return false;
    }
    return true;
  }
  return false;
}

int ScanThreadNames(std::string* first) {
  static const GetThreadDescriptionFn fn = []() -> GetThreadDescriptionFn {
    HMODULE k = ::GetModuleHandleW(L"kernelbase.dll");
    if (!k) return nullptr;
    return reinterpret_cast<GetThreadDescriptionFn>(
        ::GetProcAddress(k, "GetThreadDescription"));
  }();
  if (!fn) return 0;
  HANDLE snap = ::CreateToolhelp32Snapshot(TH32CS_SNAPTHREAD, 0);
  if (snap == INVALID_HANDLE_VALUE) return 0;
  const DWORD pid = ::GetCurrentProcessId();
  int hits = 0;
  int guard = 0;
  THREADENTRY32 te;
  te.dwSize = sizeof(te);
  if (::Thread32First(snap, &te)) {
    do {
      if (++guard > 8192) break;
      if (te.th32OwnerProcessID != pid) continue;
      HANDLE th = ::OpenThread(THREAD_QUERY_LIMITED_INFORMATION, FALSE,
                               te.th32ThreadID);
      if (!th) continue;
      PWSTR name = nullptr;
      if (SUCCEEDED(fn(th, &name)) && name) {
        const std::wstring lname = LowerW(name);
        if (IsFridaLikeThreadName(lname)) {
          ++hits;
          if (first && first->empty()) *first = Narrow(lname);
        }
        ::LocalFree(name);
      }
      ::CloseHandle(th);
    } while (::Thread32Next(snap, &te));
  }
  ::CloseHandle(snap);
  return hits;
}

int ScanFridaPipes() {
  WIN32_FIND_DATAW fd;
  HANDLE h = ::FindFirstFileW(L"\\\\.\\pipe\\*", &fd);
  if (h == INVALID_HANDLE_VALUE) return 0;
  int n = 0;
  int guard = 0;
  do {
    if (++guard > 4096) break;
    const std::wstring nm = LowerW(fd.cFileName);
    if (nm.rfind(L"frida-", 0) == 0) ++n;
  } while (::FindNextFileW(h, &fd));
  ::FindClose(h);
  return n;
}

void UpdateMemoryState(const MemStats& m, int name_hits,
                       const std::string& name_first) {
  std::lock_guard<std::mutex> lk(g_mu);
  g_state.nonimage_exec_allocs = m.allocs;
  g_state.nonimage_exec_kb = m.kb;
  g_state.mapped_exec_allocs = std::max(g_state.mapped_exec_allocs, m.mapped_allocs);
  g_state.mapped_exec_kb = std::max(g_state.mapped_exec_kb, m.mapped_kb);
  if (m.pe > g_state.pe_nonimage_exec) {
    g_state.pe_nonimage_exec = m.pe;
    g_state.pe_first = m.pe_first;
  }
  if (name_hits > g_state.name_hits) {
    g_state.name_hits = name_hits;
    g_state.name_first = name_first;
  }
}

// ── ملفات: mapping للقراءة بس ──────────────────────────────────────────────

class MappedFile {
 public:
  MappedFile() = default;
  MappedFile(const MappedFile&) = delete;
  MappedFile& operator=(const MappedFile&) = delete;
  ~MappedFile() { Close(); }

  bool Open(const std::wstring& path) {
    Close();
    file_ = ::CreateFileW(path.c_str(), GENERIC_READ,
                          FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                          nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (file_ == INVALID_HANDLE_VALUE) {
      file_ = nullptr;
      return false;
    }
    LARGE_INTEGER sz;
    if (!::GetFileSizeEx(file_, &sz) || sz.QuadPart < 0x400 ||
        sz.QuadPart > (1LL << 30)) {
      Close();
      return false;
    }
    size_ = static_cast<size_t>(sz.QuadPart);
    map_ = ::CreateFileMappingW(file_, nullptr, PAGE_READONLY, 0, 0, nullptr);
    if (!map_) {
      Close();
      return false;
    }
    view_ = static_cast<const BYTE*>(::MapViewOfFile(map_, FILE_MAP_READ, 0, 0, 0));
    if (!view_) {
      Close();
      return false;
    }
    return true;
  }

  void Close() {
    if (view_) ::UnmapViewOfFile(view_);
    if (map_) ::CloseHandle(map_);
    if (file_) ::CloseHandle(file_);
    view_ = nullptr;
    map_ = nullptr;
    file_ = nullptr;
    size_ = 0;
  }

  const BYTE* data() const { return view_; }
  size_t size() const { return size_; }

 private:
  HANDLE file_ = nullptr;
  HANDLE map_ = nullptr;
  const BYTE* view_ = nullptr;
  size_t size_ = 0;
};

// ── PE helpers ─────────────────────────────────────────────────────────────

bool ParseNt(const BYTE* base, size_t size, const IMAGE_NT_HEADERS** out) {
  if (size < sizeof(IMAGE_DOS_HEADER)) return false;
  const IMAGE_DOS_HEADER* dos = reinterpret_cast<const IMAGE_DOS_HEADER*>(base);
  if (dos->e_magic != IMAGE_DOS_SIGNATURE) return false;
  if (dos->e_lfanew < 0 ||
      static_cast<size_t>(dos->e_lfanew) + sizeof(IMAGE_NT_HEADERS) > size) {
    return false;
  }
  const IMAGE_NT_HEADERS* nt =
      reinterpret_cast<const IMAGE_NT_HEADERS*>(base + dos->e_lfanew);
  if (nt->Signature != IMAGE_NT_SIGNATURE) return false;
  const size_t sec_end = static_cast<size_t>(dos->e_lfanew) + sizeof(IMAGE_NT_HEADERS) +
                         static_cast<size_t>(nt->FileHeader.NumberOfSections) *
                             sizeof(IMAGE_SECTION_HEADER);
  if (sec_end > size) return false;
  *out = nt;
  return true;
}

// RVA → offset في ملف على القرص (raw layout).
bool RvaToFileOffset(const IMAGE_NT_HEADERS* nt, DWORD rva, size_t file_size,
                     size_t* off) {
  if (rva < nt->OptionalHeader.SizeOfHeaders) {
    *off = rva;
    return *off < file_size;
  }
  const IMAGE_SECTION_HEADER* sec = IMAGE_FIRST_SECTION(nt);
  for (WORD i = 0; i < nt->FileHeader.NumberOfSections; ++i) {
    const DWORD va = sec[i].VirtualAddress;
    const DWORD span = std::max<DWORD>(sec[i].Misc.VirtualSize, sec[i].SizeOfRawData);
    if (rva >= va && rva < va + span) {
      const DWORD delta = rva - va;
      if (delta >= sec[i].SizeOfRawData) return false;  // zero-fill مش في الملف
      const size_t o = static_cast<size_t>(sec[i].PointerToRawData) + delta;
      if (o >= file_size) return false;
      *off = o;
      return true;
    }
  }
  return false;
}

DWORD SectionCharsForRva(const IMAGE_NT_HEADERS* nt, DWORD rva) {
  const IMAGE_SECTION_HEADER* sec = IMAGE_FIRST_SECTION(nt);
  for (WORD i = 0; i < nt->FileHeader.NumberOfSections; ++i) {
    const DWORD va = sec[i].VirtualAddress;
    const DWORD span = std::max<DWORD>(sec[i].Misc.VirtualSize, sec[i].SizeOfRawData);
    if (rva >= va && rva < va + span) return sec[i].Characteristics;
  }
  return 0;
}

// ── ٣) hooks على كل exports ────────────────────────────────────────────────

// فك قفزة شائعة (أنماط inline hooks المعروفة). dest = وجهة القفزة.
// [p] = نسخة محلية من أول 16 بايت، [at] = العنوان الحقيقي للدالة في الذاكرة.
// ⚠️ [FIX] كانت القفزات النسبية (E9 و FF 25) بتتحسب من عنوان النسخة المحلية على
// الـ stack مش من عنوان الدالة الحقيقي، فالوجهة كانت غلط (ممكن تطلّع hook حقيقي
// ما اتكشفش، أو false positive لو الوجهة الغلط وقعت في private memory).
bool DecodeJumpTarget(const BYTE* p, uintptr_t at, uintptr_t* dest) {
  if (p[0] == 0xE9) {  // jmp rel32
    int32_t rel = 0;
    std::memcpy(&rel, p + 1, 4);
    *dest = at + 5 + static_cast<intptr_t>(rel);
    return true;
  }
  if (p[0] == 0xFF && p[1] == 0x25) {  // jmp [rip+disp32]
    int32_t disp = 0;
    std::memcpy(&disp, p + 2, 4);
    const uintptr_t slot = at + 6 + static_cast<intptr_t>(disp);
    uintptr_t t = 0;
    if (!SafeCopy(&t, reinterpret_cast<const void*>(slot), sizeof(t))) return false;
    *dest = t;
    return true;
  }
  if (p[0] == 0x48 && p[1] == 0xB8 && p[10] == 0xFF && p[11] == 0xE0) {
    uint64_t t = 0;  // mov rax, imm64 ; jmp rax
    std::memcpy(&t, p + 2, 8);
    *dest = static_cast<uintptr_t>(t);
    return true;
  }
  if (p[0] == 0x49 && p[1] == 0xBB && p[10] == 0x41 && p[11] == 0xFF &&
      p[12] == 0xE3) {
    uint64_t t = 0;  // mov r11, imm64 ; jmp r11
    std::memcpy(&t, p + 2, 8);
    *dest = static_cast<uintptr_t>(t);
    return true;
  }
  if (p[0] == 0x68 && p[5] == 0xC7 && p[6] == 0x44 && p[7] == 0x24 &&
      p[8] == 0x04 && p[13] == 0xC3) {  // push lo ; mov [rsp+4], hi ; ret
    uint32_t lo = 0, hi = 0;
    std::memcpy(&lo, p + 1, 4);
    std::memcpy(&hi, p + 9, 4);
    *dest = static_cast<uintptr_t>((static_cast<uint64_t>(hi) << 32) | lo);
    return true;
  }
  return false;
}

// الوجهة مش جوّه أي MEM_IMAGE (يعني private أو mapped) = trampoline محقون.
bool DestIsNonImage(uintptr_t dest) {
  MEMORY_BASIC_INFORMATION mbi;
  if (::VirtualQuery(reinterpret_cast<LPCVOID>(dest), &mbi, sizeof(mbi)) !=
      sizeof(mbi)) {
    return false;  // مش قادرين نحكم: مش إشارة قوية
  }
  if (mbi.State != MEM_COMMIT) return false;
  return mbi.Type != MEM_IMAGE;
}

void ScanExportsOfModule(const wchar_t* modname, std::set<std::string>* strong,
                         int* info, std::string* diag,
                         std::vector<std::string>* info_detail) {
  const std::string shown = Narrow(modname);
  HMODULE hm = ::GetModuleHandleW(modname);
  if (!hm) {
    *diag += shown + ":notloaded ";
    return;
  }
  const BYTE* mem = reinterpret_cast<const BYTE*>(hm);
  const IMAGE_NT_HEADERS* mnt = nullptr;
  if (!ParseNt(mem, 0x1000, &mnt)) {
    *diag += shown + ":badmem ";
    return;
  }
  const std::wstring sysdir = SystemDir();
  if (sysdir.empty()) return;
  MappedFile file;
  if (!file.Open(sysdir + L"\\" + modname)) {
    *diag += shown + ":nofile ";
    return;
  }
  const IMAGE_NT_HEADERS* dnt = nullptr;
  if (!ParseNt(file.data(), file.size(), &dnt)) {
    *diag += shown + ":baddisk ";
    return;
  }
  // الملف على القرص لازم يبقى نفس إصدار اللي في الذاكرة (تحديث ويندوز من غير
  // restart بيخلّي الاتنين مختلفين وده مش hook).
  if (dnt->FileHeader.TimeDateStamp != mnt->FileHeader.TimeDateStamp ||
      dnt->OptionalHeader.SizeOfImage != mnt->OptionalHeader.SizeOfImage) {
    *diag += shown + ":version_mismatch ";
    return;
  }
  const IMAGE_DATA_DIRECTORY dd =
      mnt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_EXPORT];
  const DWORD image_size = mnt->OptionalHeader.SizeOfImage;
  if (dd.VirtualAddress == 0 || dd.Size == 0 ||
      static_cast<size_t>(dd.VirtualAddress) + sizeof(IMAGE_EXPORT_DIRECTORY) >
          image_size) {
    return;
  }
  IMAGE_EXPORT_DIRECTORY exp{};
  if (!SafeCopy(&exp, mem + dd.VirtualAddress, sizeof(exp))) return;
  const DWORD n = std::min<DWORD>(exp.NumberOfFunctions, 20000);
  if (n == 0 || exp.AddressOfFunctions == 0) return;
  if (static_cast<size_t>(exp.AddressOfFunctions) + static_cast<size_t>(n) * 4 >
      image_size) {
    return;
  }
  const DWORD* funcs = reinterpret_cast<const DWORD*>(mem + exp.AddressOfFunctions);

  // ordinal index → اسم (لو ليه اسم)
  std::vector<std::string> names(n);
  if (exp.AddressOfNames && exp.AddressOfNameOrdinals) {
    const DWORD nn = std::min<DWORD>(exp.NumberOfNames, 20000);
    for (DWORD i = 0; i < nn; ++i) {
      DWORD name_rva = 0;
      WORD ord = 0;
      if (!SafeCopy(&name_rva, mem + exp.AddressOfNames + i * 4, 4)) break;
      if (!SafeCopy(&ord, mem + exp.AddressOfNameOrdinals + i * 2, 2)) break;
      if (ord >= n || name_rva == 0 || name_rva >= image_size) continue;
      char nb[96] = {};
      if (!SafeCopy(nb, mem + name_rva, sizeof(nb) - 1)) continue;
      names[ord] = nb;
    }
  }

  std::string mod_short = shown;
  const size_t dot = mod_short.rfind('.');
  if (dot != std::string::npos) mod_short.resize(dot);

  int checked = 0;
  for (DWORD i = 0; i < n; ++i) {
    DWORD rva = 0;
    if (!SafeCopy(&rva, &funcs[i], 4)) break;
    if (rva == 0) continue;
    if (rva >= dd.VirtualAddress && rva < dd.VirtualAddress + dd.Size) continue;  // forwarder
    if (static_cast<size_t>(rva) + 16 > image_size) continue;
    if (!(SectionCharsForRva(mnt, rva) & IMAGE_SCN_MEM_EXECUTE)) continue;
    size_t off = 0;
    if (!RvaToFileOffset(dnt, rva, file.size(), &off) || off + 16 > file.size()) {
      continue;
    }
    BYTE mb[16], db[16];
    if (!SafeCopy(mb, mem + rva, 16) || !SafeCopy(db, file.data() + off, 16)) continue;
    ++checked;
    if (std::memcmp(mb, db, 16) == 0) continue;

    std::string fname = names[i].empty() ? ("#" + std::to_string(exp.Base + i))
                                         : names[i];
    uintptr_t dest = 0;
    const bool is_jump =
        DecodeJumpTarget(mb, reinterpret_cast<uintptr_t>(mem + rva), &dest);
    if (is_jump && DestIsNonImage(dest)) {
      strong->insert(mod_short + "!" + fname);  // trampoline في ذاكرة مش image
    } else {
      ++(*info);  // قفزة لموديول (AV/EDR/shim) أو تعديل مش قفزة: تشخيص بس
      if (info_detail && info_detail->size() < 3) {
        std::string d = mod_short + "!" + fname + " mem=" + HexBytes(mb, 16) +
                        " disk=" + HexBytes(db, 16);
        d += is_jump ? (" ->" + ModuleNameFromAddr(dest)) : " ->(not_jmp)";
        info_detail->push_back(d);
      }
    }
  }
  char buf[64];
  std::snprintf(buf, sizeof(buf), "%s:%d ", shown.c_str(), checked);
  *diag += buf;
}

void RunExportScan() {
  static const wchar_t* const kMods[] = {L"ntdll.dll", L"kernelbase.dll",
                                         L"kernel32.dll", L"user32.dll",
                                         L"win32u.dll"};
  std::set<std::string> strong;
  int info = 0;
  std::string diag;
  std::vector<std::string> info_detail;
  for (const wchar_t* m : kMods) {
    ScanExportsOfModule(m, &strong, &info, &diag, &info_detail);
  }
  std::string detail;
  for (const std::string& d : info_detail) {
    if (!detail.empty()) detail += " ; ";
    detail += d;
  }
  std::lock_guard<std::mutex> lk(g_mu);
  for (const std::string& s : strong) g_state.export_hooks.insert(s);
  g_state.export_info = info;
  g_state.export_diag = diag;
  g_state.export_info_detail = detail;
}

// ── ٤) سلامة الأقسام التنفيذية: الذاكرة مقابل الملف على القرص ───────────────

struct ExecSec {
  DWORD va = 0;
  DWORD span = 0;      // min(VirtualSize, SizeOfRawData)
  DWORD raw_off = 0;
};

struct ModInfo {
  HMODULE hm = nullptr;
  std::wstring path;
  std::string name;
  int priority = 2;
};

class TextScanner {
 public:
  // بيعالج لحد [budget] بايت. لما pass كامل يخلص: بيثبّت (latch) أي صفحة اتلقت
  // مختلفة في pass *و* اللي قبله (تأكيد مرتين)، وبيحدّث [diag].
  std::string DetailFor(const std::string& key) const {
    auto it = detail_.find(key);
    return it == detail_.end() ? std::string() : it->second;
  }

  void Step(size_t budget, std::set<std::string>* latched, std::string* diag) {
    size_t used = 0;
    while (used < budget) {
      if (!built_) {
        BuildModuleList();
        mi_ = 0;
        built_ = true;
        file_ok_ = false;
        scanned_ = 0;
        skipped_ = 0;
        cur_.clear();
      }
      if (mi_ >= mods_.size()) {
        for (const std::string& k : cur_) {
          if (prev_.count(k)) latched->insert(k);
        }
        prev_ = cur_;
        ++passes_;
        char b[160];
        std::snprintf(b, sizeof(b), "passes=%d mods=%zu scannedKB=%zu skipped=%d pending=%zu",
                      passes_, mods_.size(), scanned_ / 1024, skipped_, cur_.size());
        *diag = b;
        built_ = false;
        file_.Close();
        return;
      }
      if (!file_ok_) {
        if (!BeginModule()) {
          ++skipped_;
          ++mi_;
          continue;
        }
        file_ok_ = true;
      }
      if (si_ >= secs_.size()) {
        file_.Close();
        file_ok_ = false;
        ++mi_;
        continue;
      }
      const ExecSec& s = secs_[si_];
      if (off_ >= s.span) {
        ++si_;
        off_ = 0;
        continue;
      }
      const DWORD len = std::min<DWORD>(kChunk, s.span - off_);
      CompareChunk(s, off_, len);
      off_ += len;
      used += len;
      scanned_ += len;
    }
  }

 private:
  static constexpr DWORD kChunk = 64 * 1024;

  void BuildModuleList() {
    mods_.clear();
    HMODULE hs[1024];
    DWORD needed = 0;
    if (!::K32EnumProcessModules(::GetCurrentProcess(), hs, sizeof(hs), &needed)) {
      return;
    }
    const size_t n = std::min<size_t>(needed / sizeof(HMODULE), 1024);
    const std::wstring app = AppDirLower();
    if (app.empty()) return;
    HMODULE self = ::GetModuleHandleW(nullptr);
    for (size_t i = 0; i < n; ++i) {
      wchar_t buf[MAX_PATH * 2] = {};
      const DWORD len = ::K32GetModuleFileNameExW(::GetCurrentProcess(), hs[i],
                                                  buf, ARRAYSIZE(buf));
      if (len == 0 || len >= ARRAYSIZE(buf)) continue;
      std::wstring p(buf, len);
      const std::wstring lp = LowerW(p);
      if (lp.compare(0, app.size(), app) != 0) continue;  // مش في مجلد التطبيق
      ModInfo m;
      m.hm = hs[i];
      m.path = p;
      const size_t slash = p.find_last_of(L"\\/");
      const std::wstring base = slash == std::wstring::npos ? p : p.substr(slash + 1);
      m.name = Narrow(base);
      const std::wstring lbase = LowerW(base);
      m.priority = (hs[i] == self) ? 0 : (lbase == L"flutter_windows.dll" ? 1 : 2);
      mods_.push_back(std::move(m));
    }
    std::stable_sort(mods_.begin(), mods_.end(),
                     [](const ModInfo& a, const ModInfo& b) {
                       return a.priority < b.priority;
                     });
  }

  bool BeginModule() {
    secs_.clear();
    relocs_.clear();
    si_ = 0;
    off_ = 0;
    const ModInfo& m = mods_[mi_];
    const BYTE* mem = reinterpret_cast<const BYTE*>(m.hm);
    const IMAGE_NT_HEADERS* mnt = nullptr;
    if (!ParseNt(mem, 0x1000, &mnt)) return false;
    if (!file_.Open(m.path)) return false;
    const IMAGE_NT_HEADERS* dnt = nullptr;
    if (!ParseNt(file_.data(), file_.size(), &dnt)) return false;
    // الملف على القرص لازم يبقى نفس اللي اتحمّل (مش اتبدّل بعد التحميل).
    if (dnt->FileHeader.TimeDateStamp != mnt->FileHeader.TimeDateStamp ||
        dnt->OptionalHeader.SizeOfImage != mnt->OptionalHeader.SizeOfImage ||
        dnt->OptionalHeader.CheckSum != mnt->OptionalHeader.CheckSum) {
      return false;
    }
    const IMAGE_SECTION_HEADER* sec = IMAGE_FIRST_SECTION(dnt);
    for (WORD i = 0; i < dnt->FileHeader.NumberOfSections; ++i) {
      const DWORD ch = sec[i].Characteristics;
      if (!(ch & IMAGE_SCN_MEM_EXECUTE) || (ch & IMAGE_SCN_MEM_WRITE) ||
          (ch & IMAGE_SCN_MEM_DISCARDABLE)) {
        continue;
      }
      ExecSec s;
      s.va = sec[i].VirtualAddress;
      s.span = std::min<DWORD>(sec[i].Misc.VirtualSize, sec[i].SizeOfRawData);
      s.raw_off = sec[i].PointerToRawData;
      if (s.span == 0) continue;
      if (static_cast<size_t>(s.raw_off) + s.span > file_.size()) continue;
      if (static_cast<size_t>(s.va) + s.span > mnt->OptionalHeader.SizeOfImage) continue;
      secs_.push_back(s);
    }
    LoadRelocations(dnt);
    return !secs_.empty();
  }

  // مواضع الـ relocations (بيتم تطبيقها وقت التحميل فبتختلف عن القرص عادي).
  void LoadRelocations(const IMAGE_NT_HEADERS* dnt) {
    const IMAGE_DATA_DIRECTORY rd =
        dnt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_BASERELOC];
    if (rd.VirtualAddress == 0 || rd.Size == 0 || rd.Size > (64u << 20)) return;
    size_t off = 0;
    if (!RvaToFileOffset(dnt, rd.VirtualAddress, file_.size(), &off)) return;
    const size_t avail = std::min<size_t>(rd.Size, file_.size() - off);
    std::vector<BYTE> rb(avail);
    if (!SafeCopy(rb.data(), file_.data() + off, avail)) return;
    size_t pos = 0;
    while (pos + sizeof(IMAGE_BASE_RELOCATION) <= rb.size()) {
      IMAGE_BASE_RELOCATION blk;
      std::memcpy(&blk, rb.data() + pos, sizeof(blk));
      if (blk.SizeOfBlock < sizeof(IMAGE_BASE_RELOCATION) ||
          pos + blk.SizeOfBlock > rb.size()) {
        break;
      }
      const size_t count = (blk.SizeOfBlock - sizeof(IMAGE_BASE_RELOCATION)) / 2;
      for (size_t i = 0; i < count; ++i) {
        WORD e = 0;
        std::memcpy(&e, rb.data() + pos + sizeof(IMAGE_BASE_RELOCATION) + i * 2, 2);
        const WORD type = e >> 12;
        const DWORD rva = blk.VirtualAddress + (e & 0x0FFF);
        BYTE len = 0;
        if (type == IMAGE_REL_BASED_DIR64) len = 8;
        else if (type == IMAGE_REL_BASED_HIGHLOW) len = 4;
        if (len) relocs_.emplace_back(rva, len);
      }
      pos += blk.SizeOfBlock;
    }
    std::sort(relocs_.begin(), relocs_.end());
  }

  void CompareChunk(const ExecSec& s, DWORD off, DWORD len) {
    const ModInfo& m = mods_[mi_];
    const DWORD rva0 = s.va + off;
    mbuf_.resize(len);
    dbuf_.resize(len);
    if (!SafeCopy(mbuf_.data(), reinterpret_cast<const BYTE*>(m.hm) + rva0, len) ||
        !SafeCopy(dbuf_.data(), file_.data() + s.raw_off + off, len)) {
      ++skipped_;
      return;
    }
    auto it = std::lower_bound(
        relocs_.begin(), relocs_.end(),
        std::make_pair(static_cast<DWORD>(rva0 > 8 ? rva0 - 8 : 0), static_cast<BYTE>(0)));
    for (; it != relocs_.end() && it->first < rva0 + len; ++it) {
      const DWORD lo = std::max<DWORD>(it->first, rva0);
      const DWORD hi = std::min<DWORD>(it->first + it->second, rva0 + len);
      if (lo < hi) {
        std::memset(mbuf_.data() + (lo - rva0), 0, hi - lo);
        std::memset(dbuf_.data() + (lo - rva0), 0, hi - lo);
      }
    }
    if (std::memcmp(mbuf_.data(), dbuf_.data(), len) == 0) return;
    DWORD first = 0;
    while (first < len && mbuf_[first] == dbuf_[first]) ++first;
    const DWORD page = (rva0 + first) & ~0xFFFu;
    const std::string key = m.name + ":+0x" + HexU64(page);
    cur_.insert(key);
    // 🩺 تفاصيل أول اختلاف في الصفحة: عدد البايتات المختلفة (1-8 = patch/hook،
    // كتير = حاجة تانية) + 16 بايت من الذاكرة والقرص من أول اختلاف.
    if (detail_.size() < 32 || detail_.count(key)) {
      DWORD ndiff = 0;
      for (DWORD i = first; i < len; ++i) {
        if (mbuf_[i] != dbuf_[i]) ++ndiff;
      }
      const size_t n = std::min<DWORD>(16, len - first);
      detail_[key] = "rva=0x" + HexU64(rva0 + first) +
                     " ndiff=" + std::to_string(ndiff) + "/" +
                     std::to_string(len) + " mem=" +
                     HexBytes(mbuf_.data() + first, n) +
                     " disk=" + HexBytes(dbuf_.data() + first, n);
    }
  }

  std::vector<ModInfo> mods_;
  size_t mi_ = 0;
  bool built_ = false;
  bool file_ok_ = false;
  MappedFile file_;
  std::vector<ExecSec> secs_;
  size_t si_ = 0;
  DWORD off_ = 0;
  std::vector<std::pair<DWORD, BYTE>> relocs_;
  std::vector<BYTE> mbuf_, dbuf_;
  std::set<std::string> cur_, prev_;
  std::map<std::string, std::string> detail_;
  int passes_ = 0;
  size_t scanned_ = 0;
  int skipped_ = 0;
};

// ── thread المراقبة ────────────────────────────────────────────────────────

DWORD WINAPI WatchdogProc(LPVOID) {
  std::mt19937 rng(static_cast<unsigned>(::GetTickCount64() ^
                                         (::GetCurrentThreadId() * 2654435761u)));
  TextScanner text;
  ULONGLONG last_pipes = 0, last_exports = 0;
  for (;;) {
    const ULONGLONG now = ::GetTickCount64();

    // 🔒 [تقوية الـ threads] كل دورة (~1-3.5 ثانية، أسرع من الفحص الدوري 4-7 ثواني):
    // thread بدايته في ذاكرة private + latch لو اتأكّد (حتى لو الـ thread خلص).
    PollForeignThreadLatch();

    // 🔒 [فحص حاملي الـ handles] لقطة handles النظام كل ~7-13 ثانية (self rate-limited).
    PollHandleHolders();

    {
      std::string first;
      const int names = ScanThreadNames(&first);
      UpdateMemoryState(ScanNonImageExec(), names, first);
    }

    if (last_pipes == 0 || now - last_pipes > 9000) {
      last_pipes = now;
      const int p = ScanFridaPipes();
      std::lock_guard<std::mutex> lk(g_mu);
      g_state.pipes = std::max(g_state.pipes, p);
    }

    if (last_exports == 0 || now - last_exports > 25000 + (rng() % 15000)) {
      last_exports = now;
      RunExportScan();
    }

    {
      std::set<std::string> latched;
      std::string diag;
      text.Step(3u * 1024u * 1024u, &latched, &diag);
      std::lock_guard<std::mutex> lk(g_mu);
      for (const std::string& s : latched) {
        g_state.text_mismatch.insert(s);
        const std::string d = text.DetailFor(s);
        if (!d.empty()) g_state.text_detail[s] = d;
      }
      if (!diag.empty()) g_state.text_diag = diag;
    }

    {
      std::lock_guard<std::mutex> lk(g_mu);
      ++g_state.cycles;
    }
    g_beat.fetch_add(1);
    ::Sleep(1200 + (rng() % 2200));  // توقيت عشوائي: مفيش نمط ثابت
  }
  return 0;
}

}  // namespace

// ── الواجهة العامة ─────────────────────────────────────────────────────────

std::string BuildIdString() {
  std::string s = std::string(__DATE__) + " " + __TIME__;
#ifdef BUILD_ID
  s += " ";
  s += BUILD_ID;
#endif
  return s;
}

void StartStructuralWatchdog() {
#if STRUCTURAL_CHECKS
  bool expected = false;
  if (!g_started.compare_exchange_strong(expected, true)) return;
  HANDLE t = ::CreateThread(nullptr, 0, WatchdogProc, nullptr, 0, nullptr);
  if (t) {
    ::CloseHandle(t);
    std::lock_guard<std::mutex> lk(g_mu);
    g_state.active = true;
  }
  // فشل CreateThread: active=false والـ Dart بيسجّله (fail-open بس بيتسجّل).
#endif
}

void FillStructuralResult(NativeCheckResult* r) {
  if (!r) return;
  r->build_id = BuildIdString();
#if STRUCTURAL_CHECKS
  // لقطة سريعة من thread المستدعي (مكان وتوقيت تاني غير thread المراقبة).
  {
    std::string first;
    const int names = ScanThreadNames(&first);
    UpdateMemoryState(ScanNonImageExec(), names, first);
  }
  std::lock_guard<std::mutex> lk(g_mu);
  r->structural_active = g_state.active;
  r->structural_beat = g_beat.load();
  r->nonimage_exec_allocs = g_state.nonimage_exec_allocs;
  r->nonimage_exec_kb = g_state.nonimage_exec_kb;
  r->mapped_exec_allocs = g_state.mapped_exec_allocs;
  r->mapped_exec_kb = g_state.mapped_exec_kb;
  r->pe_nonimage_exec = g_state.pe_nonimage_exec;
  r->pe_nonimage_first = g_state.pe_first;
  r->frida_thread_names = g_state.name_hits;
  r->frida_thread_names_first = g_state.name_first;
  r->frida_pipes = g_state.pipes;
  r->export_hooks = JoinLimited(g_state.export_hooks, 6);
  r->export_hooks_count = static_cast<int>(g_state.export_hooks.size());
  r->export_hooks_info = g_state.export_info;
  r->text_mismatch = JoinLimited(g_state.text_mismatch, 6);
  r->text_mismatch_count = static_cast<int>(g_state.text_mismatch.size());
  {
    // 🩺 تفاصيل تشخيصية للبلاغين (export_hooks_info / text_mismatch).
    std::string det;
    if (!g_state.export_info_detail.empty()) {
      det += "exp: " + g_state.export_info_detail;
    }
    size_t shown = 0;
    for (const auto& kv : g_state.text_detail) {
      if (shown++ >= 3) break;
      if (!det.empty()) det += " | ";
      det += "text " + kv.first + " " + kv.second;
    }
    r->structural_detail = det;
  }
  r->structural_diag = "cycles=" + std::to_string(g_state.cycles) +
                       " exp[" + g_state.export_diag + "] text[" +
                       g_state.text_diag + "]";
#endif
}
