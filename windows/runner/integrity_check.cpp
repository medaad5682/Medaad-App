#include "integrity_check.h"

#include <windows.h>
#include <bcrypt.h>

#include <algorithm>
#include <cstring>
#include <cwctype>
#include <set>
#include <string>
#include <vector>

#pragma comment(lib, "bcrypt.lib")

namespace {

IntegrityResult g_last;

// 🔒 [المرحلة 2 - ٦] لقطة من الملفات اللي اتتحقق منها (للـ RecheckAppIntegrity).
struct SnapEntry {
  std::string rel;      // المسار النسبي كما في المانيفست
  std::wstring full;    // المسار الكامل
  bool is_meta;         // integrity.manifest / integrity.sig
  unsigned char hash[32];
  ULONGLONG size;
  ULONGLONG mtime;
};
std::vector<SnapEntry> g_snap;
std::set<std::wstring> g_listed;
std::wstring g_app_dir;

bool StampOf(const std::wstring& path, ULONGLONG* size, ULONGLONG* mtime) {
  WIN32_FILE_ATTRIBUTE_DATA fa;
  if (!::GetFileAttributesExW(path.c_str(), GetFileExInfoStandard, &fa)) {
    return false;
  }
  *size = (static_cast<ULONGLONG>(fa.nFileSizeHigh) << 32) | fa.nFileSizeLow;
  *mtime = (static_cast<ULONGLONG>(fa.ftLastWriteTime.dwHighDateTime) << 32) |
           fa.ftLastWriteTime.dwLowDateTime;
  return true;
}

IntegrityResult Fail(const char* reason, const std::string& detail = "") {
  IntegrityResult r;
  r.status = IntegrityResult::Status::kFailed;
  r.reason = reason;
  r.detail = detail;
  return r;
}

int HexDigit(char c) {
  if (c >= '0' && c <= '9') return c - '0';
  if (c >= 'a' && c <= 'f') return c - 'a' + 10;
  if (c >= 'A' && c <= 'F') return c - 'A' + 10;
  return -1;
}

bool HexToBytes(const std::string& hex, std::vector<unsigned char>* out) {
  out->clear();
  if (hex.empty() || (hex.size() % 2) != 0) return false;
  for (size_t i = 0; i + 1 < hex.size(); i += 2) {
    const int hi = HexDigit(hex[i]);
    const int lo = HexDigit(hex[i + 1]);
    if (hi < 0 || lo < 0) {
      out->clear();
      return false;
    }
    out->push_back(static_cast<unsigned char>((hi << 4) | lo));
  }
  return true;
}

std::wstring Widen(const std::string& s) {
  if (s.empty()) return L"";
  const int n = ::MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, s.data(),
                                      static_cast<int>(s.size()), nullptr, 0);
  if (n <= 0) return L"";
  std::wstring w(static_cast<size_t>(n), L'\0');
  ::MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, s.data(),
                        static_cast<int>(s.size()), &w[0], n);
  return w;
}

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

std::wstring Lower(std::wstring s) {
  std::transform(s.begin(), s.end(), s.begin(),
                 [](wchar_t c) { return static_cast<wchar_t>(std::towlower(c)); });
  return s;
}

bool ReadWholeFile(const std::wstring& path, std::vector<unsigned char>* out) {
  out->clear();
  HANDLE h = ::CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr,
                           OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (h == INVALID_HANDLE_VALUE) return false;
  LARGE_INTEGER size;
  if (!::GetFileSizeEx(h, &size) || size.QuadPart < 0 ||
      size.QuadPart > (16 * 1024 * 1024)) {  // المانيفست/التوقيع صغار جدًا
    ::CloseHandle(h);
    return false;
  }
  out->resize(static_cast<size_t>(size.QuadPart));
  size_t done = 0;
  while (done < out->size()) {
    DWORD got = 0;
    const DWORD want = static_cast<DWORD>(
        std::min<size_t>(out->size() - done, 1u << 20));
    if (!::ReadFile(h, out->data() + done, want, &got, nullptr) || got == 0) {
      ::CloseHandle(h);
      out->clear();
      return false;
    }
    done += got;
  }
  ::CloseHandle(h);
  return true;
}

// SHA-256 عبر CNG (bcrypt.dll). provider واحد لكل الفحص.
class Sha256Provider {
 public:
  Sha256Provider() {
    if (!BCRYPT_SUCCESS(::BCryptOpenAlgorithmProvider(
            &alg_, BCRYPT_SHA256_ALGORITHM, nullptr, 0))) {
      alg_ = nullptr;
    }
  }
  ~Sha256Provider() {
    if (alg_) ::BCryptCloseAlgorithmProvider(alg_, 0);
  }
  bool ok() const { return alg_ != nullptr; }

  bool HashBuffer(const unsigned char* data, size_t len,
                  unsigned char out[32]) const {
    BCRYPT_HASH_HANDLE h = nullptr;
    if (!alg_ ||
        !BCRYPT_SUCCESS(::BCryptCreateHash(alg_, &h, nullptr, 0, nullptr, 0, 0))) {
      return false;
    }
    bool ok = true;
    size_t off = 0;
    while (ok && off < len) {
      const ULONG chunk =
          static_cast<ULONG>(std::min<size_t>(len - off, 1u << 24));
      ok = BCRYPT_SUCCESS(::BCryptHashData(
          h, const_cast<PUCHAR>(data + off), chunk, 0));
      off += chunk;
    }
    ok = ok && BCRYPT_SUCCESS(::BCryptFinishHash(h, out, 32, 0));
    ::BCryptDestroyHash(h);
    return ok;
  }

  // false لو الملف مش موجود/اتعذّرت قراءته.
  bool HashFile(const std::wstring& path, unsigned char out[32]) const {
    HANDLE f = ::CreateFileW(path.c_str(), GENERIC_READ,
                             FILE_SHARE_READ | FILE_SHARE_DELETE, nullptr,
                             OPEN_EXISTING, FILE_FLAG_SEQUENTIAL_SCAN, nullptr);
    if (f == INVALID_HANDLE_VALUE) return false;
    BCRYPT_HASH_HANDLE h = nullptr;
    if (!alg_ ||
        !BCRYPT_SUCCESS(::BCryptCreateHash(alg_, &h, nullptr, 0, nullptr, 0, 0))) {
      ::CloseHandle(f);
      return false;
    }
    std::vector<unsigned char> buf(1u << 20);
    bool ok = true;
    for (;;) {
      DWORD got = 0;
      if (!::ReadFile(f, buf.data(), static_cast<DWORD>(buf.size()), &got,
                      nullptr)) {
        ok = false;
        break;
      }
      if (got == 0) break;
      if (!BCRYPT_SUCCESS(::BCryptHashData(h, buf.data(), got, 0))) {
        ok = false;
        break;
      }
    }
    ok = ok && BCRYPT_SUCCESS(::BCryptFinishHash(h, out, 32, 0));
    ::BCryptDestroyHash(h);
    ::CloseHandle(f);
    return ok;
  }

 private:
  BCRYPT_ALG_HANDLE alg_ = nullptr;
};

// يتحقق من توقيع ECDSA P-256 (raw r||s، 64 بايت) على SHA-256 للمانيفست.
// بيرجّع 1 = سليم، 0 = توقيع غلط، -1 = المفتاح نفسه/الـ API فشل.
int VerifySignature(const std::vector<unsigned char>& pubkey_xy,
                    const unsigned char hash[32],
                    const std::vector<unsigned char>& sig) {
  if (pubkey_xy.size() != 64 || sig.size() != 64) return 0;

  BCRYPT_ALG_HANDLE alg = nullptr;
  if (!BCRYPT_SUCCESS(::BCryptOpenAlgorithmProvider(
          &alg, BCRYPT_ECDSA_P256_ALGORITHM, nullptr, 0))) {
    return -1;
  }

  std::vector<unsigned char> blob(sizeof(BCRYPT_ECCKEY_BLOB) + 64);
  BCRYPT_ECCKEY_BLOB header;
  header.dwMagic = BCRYPT_ECDSA_PUBLIC_P256_MAGIC;
  header.cbKey = 32;
  memcpy(blob.data(), &header, sizeof(header));
  memcpy(blob.data() + sizeof(header), pubkey_xy.data(), 64);

  BCRYPT_KEY_HANDLE key = nullptr;
  int result = -1;
  if (BCRYPT_SUCCESS(::BCryptImportKeyPair(
          alg, nullptr, BCRYPT_ECCPUBLIC_BLOB, &key, blob.data(),
          static_cast<ULONG>(blob.size()), 0))) {
    const NTSTATUS st = ::BCryptVerifySignature(
        key, nullptr, const_cast<PUCHAR>(hash), 32,
        const_cast<PUCHAR>(sig.data()), static_cast<ULONG>(sig.size()), 0);
    result = BCRYPT_SUCCESS(st) ? 1 : 0;
    ::BCryptDestroyKey(key);
  }
  ::BCryptCloseAlgorithmProvider(alg, 0);
  return result;
}

// مسار نسبي آمن؟ (بدون مسار مطلق، بدون ":"، بدون ".." ).
bool IsSafeRelativePath(const std::string& p) {
  if (p.empty() || p.size() > 400) return false;
  if (p[0] == '/' || p[0] == '\\') return false;
  if (p.find(':') != std::string::npos) return false;
  size_t start = 0;
  while (start <= p.size()) {
    size_t end = p.find_first_of("/\\", start);
    if (end == std::string::npos) end = p.size();
    if (p.compare(start, end - start, "..") == 0) return false;
    start = end + 1;
  }
  return true;
}

std::wstring JoinPath(const std::wstring& dir, const std::string& rel_utf8) {
  std::wstring rel = Widen(rel_utf8);
  std::replace(rel.begin(), rel.end(), L'/', L'\\');
  std::wstring base = dir;
  if (!base.empty() && base.back() != L'\\') base += L'\\';
  return base + rel;
}

bool EndsWithAny(const std::wstring& lower_name) {
  static const wchar_t* kExts[] = {L".dll", L".exe", L".so", L".sys", L".ocx",
                                   L".scr", L".com", L".node"};
  for (const wchar_t* e : kExts) {
    const std::wstring ext(e);
    if (lower_name.size() >= ext.size() &&
        lower_name.compare(lower_name.size() - ext.size(), ext.size(), ext) ==
            0) {
      return true;
    }
  }
  return false;
}

// يجمع كل الملفات التنفيذية/المكتبات تحت [dir] (مسارات نسبية lowercase).
void CollectBinaries(const std::wstring& root, const std::wstring& rel_dir,
                     std::vector<std::wstring>* out, int depth) {
  if (depth > 12) return;
  const std::wstring dir = rel_dir.empty() ? root : root + L"\\" + rel_dir;
  WIN32_FIND_DATAW fd;
  HANDLE h = ::FindFirstFileW((dir + L"\\*").c_str(), &fd);
  if (h == INVALID_HANDLE_VALUE) return;
  do {
    const std::wstring name = fd.cFileName;
    if (name == L"." || name == L"..") continue;
    const std::wstring rel = rel_dir.empty() ? name : rel_dir + L"\\" + name;
    if (fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) {
      // مش بنتبع الـ reparse points (junction/symlink) عشان ما نلفّش برّه المجلد.
      if (!(fd.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT)) {
        CollectBinaries(root, rel, out, depth + 1);
      }
    } else if (EndsWithAny(Lower(name))) {
      out->push_back(Lower(rel));
    }
  } while (::FindNextFileW(h, &fd));
  ::FindClose(h);
}

IntegrityResult Compute(const std::wstring& app_dir) {
  const std::string pubkey_hex(INTEGRITY_PUBKEY_HEX);
  if (pubkey_hex.empty()) return IntegrityResult();  // kNotConfigured

  std::vector<unsigned char> pubkey;
  if (!HexToBytes(pubkey_hex, &pubkey) || pubkey.size() != 64) {
    return Fail("key_invalid");
  }

  Sha256Provider sha;
  if (!sha.ok()) return Fail("io_error", "bcrypt");

  std::vector<unsigned char> manifest;
  std::vector<unsigned char> sig;
  if (!ReadWholeFile(JoinPath(app_dir, "integrity.manifest"), &manifest) ||
      manifest.empty() ||
      !ReadWholeFile(JoinPath(app_dir, "integrity.sig"), &sig)) {
    return Fail("manifest_missing");
  }

  unsigned char manifest_hash[32];
  if (!sha.HashBuffer(manifest.data(), manifest.size(), manifest_hash)) {
    return Fail("io_error", "hash_manifest");
  }
  const int sig_ok = VerifySignature(pubkey, manifest_hash, sig);
  if (sig_ok < 0) return Fail("key_invalid");
  if (sig_ok == 0) return Fail("bad_signature");

  // 🔒 [المرحلة 2 - ٦] لقطة المانيفست والتوقيع نفسهم + كل ملف بيتحقق منه تحت.
  std::vector<SnapEntry> snap;
  for (const char* meta : {"integrity.manifest", "integrity.sig"}) {
    SnapEntry e;
    e.rel = meta;
    e.full = JoinPath(app_dir, meta);
    e.is_meta = true;
    memset(e.hash, 0, sizeof(e.hash));
    e.size = 0;
    e.mtime = 0;
    if (!StampOf(e.full, &e.size, &e.mtime)) return Fail("manifest_missing");
    snap.push_back(e);
  }

  // تحليل المانيفست: "<64 hex>␠␠<path>" لكل سطر.
  const std::string text(manifest.begin(), manifest.end());
  std::set<std::wstring> listed;
  size_t pos = 0;
  size_t entries = 0;
  while (pos < text.size()) {
    size_t eol = text.find('\n', pos);
    if (eol == std::string::npos) eol = text.size();
    std::string line = text.substr(pos, eol - pos);
    pos = eol + 1;
    if (!line.empty() && line.back() == '\r') line.pop_back();
    if (line.empty()) continue;

    if (line.size() < 67 || line[64] != ' ' || line[65] != ' ') {
      return Fail("manifest_invalid");
    }
    std::vector<unsigned char> expected;
    if (!HexToBytes(line.substr(0, 64), &expected) || expected.size() != 32) {
      return Fail("manifest_invalid");
    }
    const std::string rel = line.substr(66);
    if (!IsSafeRelativePath(rel)) return Fail("manifest_invalid");

    unsigned char actual[32];
    if (!sha.HashFile(JoinPath(app_dir, rel), actual)) {
      return Fail("file_missing", rel);
    }
    if (memcmp(actual, expected.data(), 32) != 0) {
      return Fail("hash_mismatch", rel);
    }
    std::wstring key = Widen(rel);
    std::replace(key.begin(), key.end(), L'/', L'\\');
    listed.insert(Lower(key));
    ++entries;

    SnapEntry e;
    e.rel = rel;
    e.full = JoinPath(app_dir, rel);
    e.is_meta = false;
    memcpy(e.hash, expected.data(), 32);
    e.size = 0;
    e.mtime = 0;
    StampOf(e.full, &e.size, &e.mtime);
    snap.push_back(e);
  }
  if (entries == 0) return Fail("manifest_invalid");

  // أي DLL/EXE/SO زيادة مش في المانيفست = ملف مزروع.
  std::vector<std::wstring> binaries;
  CollectBinaries(app_dir, L"", &binaries, 0);
  for (const std::wstring& b : binaries) {
    if (listed.find(b) == listed.end()) {
      return Fail("unexpected_file", Narrow(b));
    }
  }

  g_snap = std::move(snap);
  g_listed = listed;
  g_app_dir = app_dir;

  IntegrityResult ok;
  ok.status = IntegrityResult::Status::kOk;
  return ok;
}

}  // namespace

IntegrityResult VerifyAppIntegrity(const std::wstring& app_dir) {
  g_last = Compute(app_dir);
  return g_last;
}

const IntegrityResult& LastIntegrityResult() { return g_last; }

bool GetVerifiedBinaryList(std::vector<std::wstring>* out) {
  if (!out) return false;
  out->clear();
  if (g_last.status != IntegrityResult::Status::kOk || g_listed.empty()) {
    return false;
  }
  out->assign(g_listed.begin(), g_listed.end());
  return true;
}

IntegrityResult RecheckAppIntegrity() {
  if (g_last.status != IntegrityResult::Status::kOk) return g_last;
  if (g_snap.empty() || g_app_dir.empty()) return g_last;

  Sha256Provider sha;
  for (SnapEntry& e : g_snap) {
    ULONGLONG size = 0, mtime = 0;
    if (!StampOf(e.full, &size, &mtime)) return Fail("file_missing", e.rel);
    if (size == e.size && mtime == e.mtime) continue;

    if (e.is_meta) {
      // المانيفست/التوقيع نفسهم اتغيّروا: فحص كامل من الأول.
      const IntegrityResult full = Compute(g_app_dir);
      return full;
    }
    unsigned char actual[32];
    if (!sha.ok() || !sha.HashFile(e.full, actual)) {
      return Fail("io_error", e.rel);
    }
    if (memcmp(actual, e.hash, 32) != 0) return Fail("hash_mismatch", e.rel);
    e.size = size;  // نفس المحتوى (وقت التعديل بس اتغيّر)
    e.mtime = mtime;
  }

  std::vector<std::wstring> binaries;
  CollectBinaries(g_app_dir, L"", &binaries, 0);
  for (const std::wstring& b : binaries) {
    if (g_listed.find(b) == g_listed.end()) {
      return Fail("unexpected_file", Narrow(b));
    }
  }

  IntegrityResult ok;
  ok.status = IntegrityResult::Status::kOk;
  return ok;
}
