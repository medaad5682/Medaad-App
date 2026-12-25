#include "device_id_store.h"

#include "native_checks.h"

#include <windows.h>

#include <bcrypt.h>
#include <wincrypt.h>
#include <dpapi.h>  // CryptProtectMemory / CryptUnprotectMemory (crypt32.lib)

#include <cstring>
#include <mutex>
#include <vector>

namespace device_id_store {
namespace {

std::mutex g_mutex;
bool g_has = false;
bool g_dpapi = false;           // true = CryptProtectMemory، false = XOR
size_t g_len = 0;               // الطول الحقيقي للمعرّف (بدون padding)
std::string g_source;           // وصف المصدر (مش سر)
std::vector<BYTE> g_blob;       // المعرّف مشفّر
BYTE g_key[32] = {};            // مفتاح XOR (بيُستخدم في الوضع الاحتياطي بس)

constexpr size_t kMaxIdLen = 512;

void ZeroString(std::string* s) {
  if (s && !s->empty()) SecureZeroMemory(&(*s)[0], s->size());
}

// بيشفّر [id] ويخزّنه. لازم يتنادى والـ mutex ممسوك.
bool StoreLocked(const std::string& id, const std::string& source) {
  if (id.empty() || id.size() > kMaxIdLen) return false;

  // 1) المحاولة الأساسية: CryptProtectMemory (الحجم لازم مضاعف لـ 16 بايت).
  const size_t block = CRYPTPROTECTMEMORY_BLOCK_SIZE;
  const size_t padded = ((id.size() + block - 1) / block) * block;
  std::vector<BYTE> buf(padded, 0);
  std::memcpy(buf.data(), id.data(), id.size());
  if (::CryptProtectMemory(buf.data(), static_cast<DWORD>(padded),
                           CRYPTPROTECTMEMORY_SAME_PROCESS)) {
    g_blob = buf;  // مشفّر بالفعل
    g_dpapi = true;
    g_len = id.size();
    g_source = source;
    g_has = true;
    return true;
  }
  SecureZeroMemory(buf.data(), buf.size());

  // 2) الاحتياطي: XOR بمفتاح عشوائي لكل تشغيل (من غير padding عشان ما نسرّبش
  // أجزاء من المفتاح).
  BYTE key[sizeof(g_key)] = {};
  if (!BCRYPT_SUCCESS(::BCryptGenRandom(nullptr, key, sizeof(key),
                                        BCRYPT_USE_SYSTEM_PREFERRED_RNG))) {
    SecureZeroMemory(key, sizeof(key));
    return false;
  }
  std::vector<BYTE> x(id.size());
  for (size_t i = 0; i < id.size(); ++i) {
    x[i] = static_cast<BYTE>(static_cast<BYTE>(id[i]) ^ key[i % sizeof(key)]);
  }
  std::memcpy(g_key, key, sizeof(key));
  SecureZeroMemory(key, sizeof(key));
  g_blob = x;
  g_dpapi = false;
  g_len = id.size();
  g_source = source;
  g_has = true;
  return true;
}

const wchar_t kRegKey[] = L"Software\\MedaadApp\\Security";
const wchar_t kRegValue[] = L"did";
const char kEntropy[] = "medaad-did-v1";
constexpr size_t kPersistedLen = 6 + 32;  // "win_p_" + 32 hex

bool IsValidPersisted(const std::string& s) {
  if (s.size() != kPersistedLen || s.compare(0, 6, "win_p_") != 0) return false;
  for (size_t i = 6; i < s.size(); ++i) {
    const char c = s[i];
    if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))) return false;
  }
  return true;
}

DATA_BLOB EntropyBlob() {
  DATA_BLOB b;
  b.pbData = reinterpret_cast<BYTE*>(const_cast<char*>(kEntropy));
  b.cbData = static_cast<DWORD>(sizeof(kEntropy) - 1);
  return b;
}

// بيقرا المعرّف المحفوظ (DPAPI) من HKCU. فاضي لو مش موجود / تالف / مش بيتفك.
std::string LoadPersisted() {
  DWORD size = 0;
  if (::RegGetValueW(HKEY_CURRENT_USER, kRegKey, kRegValue, RRF_RT_REG_BINARY,
                     nullptr, nullptr, &size) != ERROR_SUCCESS ||
      size == 0 || size > 4096) {
    return std::string();
  }
  std::vector<BYTE> enc(size);
  if (::RegGetValueW(HKEY_CURRENT_USER, kRegKey, kRegValue, RRF_RT_REG_BINARY,
                     nullptr, enc.data(), &size) != ERROR_SUCCESS) {
    return std::string();
  }
  DATA_BLOB in;
  in.pbData = enc.data();
  in.cbData = size;
  DATA_BLOB entropy = EntropyBlob();
  DATA_BLOB out = {};
  std::string id;
  if (::CryptUnprotectData(&in, nullptr, &entropy, nullptr, nullptr,
                           CRYPTPROTECT_UI_FORBIDDEN, &out)) {
    id.assign(reinterpret_cast<const char*>(out.pbData), out.cbData);
    SecureZeroMemory(out.pbData, out.cbData);
    ::LocalFree(out.pbData);
  }
  if (!IsValidPersisted(id)) {
    ZeroString(&id);
    return std::string();
  }
  return id;
}

// بيولّد معرّف عشوائي جديد ويحفظه مشفّر. فاضي لو الحفظ فشل (لأن معرّف مش
// هيتحفظ = هيتغيّر كل تشغيل، وده بالظبط اللي مش عايزينه).
std::string CreatePersisted() {
  BYTE rnd[16] = {};
  if (!BCRYPT_SUCCESS(::BCryptGenRandom(nullptr, rnd, sizeof(rnd),
                                        BCRYPT_USE_SYSTEM_PREFERRED_RNG))) {
    return std::string();
  }
  static const char* kHex = "0123456789abcdef";
  std::string id = "win_p_";
  for (BYTE b : rnd) {
    id.push_back(kHex[b >> 4]);
    id.push_back(kHex[b & 0xF]);
  }
  SecureZeroMemory(rnd, sizeof(rnd));

  DATA_BLOB in;
  in.pbData = reinterpret_cast<BYTE*>(&id[0]);
  in.cbData = static_cast<DWORD>(id.size());
  DATA_BLOB entropy = EntropyBlob();
  DATA_BLOB out = {};
  if (!::CryptProtectData(&in, nullptr, &entropy, nullptr, nullptr,
                          CRYPTPROTECT_UI_FORBIDDEN, &out)) {
    ZeroString(&id);
    return std::string();
  }
  const LSTATUS st = ::RegSetKeyValueW(HKEY_CURRENT_USER, kRegKey, kRegValue,
                                       REG_BINARY, out.pbData, out.cbData);
  ::LocalFree(out.pbData);
  if (st != ERROR_SUCCESS) {
    ZeroString(&id);
    return std::string();
  }
  return id;
}

}  // namespace

bool EnsurePersistedFallback() {
  std::lock_guard<std::mutex> lock(g_mutex);
  if (g_has) return true;
  std::string id = LoadPersisted();
  if (id.empty()) id = CreatePersisted();
  if (id.empty()) return false;
  const bool ok = StoreLocked(id, "persisted-dpapi");
  ZeroString(&id);
  return ok;
}

bool EnsureFromHardware() {
  std::lock_guard<std::mutex> lock(g_mutex);
  if (g_has) return true;

  // من غير قرص: المعرّف بيستخدم MachineGuid + SMBIOS UUID بس، وفتح
  // \\.\PhysicalDrive0 كان بيبطّأ ومالوش لازمة هنا.
  HardwareFingerprint fp = GetHardwareFingerprint(/*include_disk=*/false);

  // نفس صيغة Dart القديمة بالظبط (windows_device_id.dart):
  //   win_v2_<16 من MachineGuid-hash><16 من SMBIOS-hash>   أو
  //   win_v2g_<16 من MachineGuid-hash>
  std::string id;
  if (fp.machine_guid.size() >= 16) {
    const std::string g = fp.machine_guid.substr(0, 16);
    if (fp.smbios_uuid.size() >= 16) {
      id = "win_v2_" + g + fp.smbios_uuid.substr(0, 16);
    } else {
      id = "win_v2g_" + g;
    }
  }

  ZeroString(&fp.machine_guid);
  ZeroString(&fp.smbios_uuid);
  ZeroString(&fp.disk_serial);
  ZeroString(&fp.composite);

  if (id.empty()) return false;
  const bool ok = StoreLocked(id, "hardware");
  ZeroString(&id);
  return ok;
}

bool SetFallback(const std::string& id, const std::string& source) {
  std::lock_guard<std::mutex> lock(g_mutex);
  if (g_has) return true;  // الأولوية للي اتحسب من العتاد
  return StoreLocked(id, source.empty() ? std::string("fallback") : source);
}

bool HasId() {
  std::lock_guard<std::mutex> lock(g_mutex);
  return g_has;
}

std::string Source() {
  std::lock_guard<std::mutex> lock(g_mutex);
  return g_has ? g_source : std::string();
}

bool Get(std::string* out) {
  if (out == nullptr) return false;
  std::lock_guard<std::mutex> lock(g_mutex);
  if (!g_has) return false;

  std::vector<BYTE> tmp(g_blob);
  bool ok = true;
  if (g_dpapi) {
    ok = ::CryptUnprotectMemory(tmp.data(), static_cast<DWORD>(tmp.size()),
                                CRYPTPROTECTMEMORY_SAME_PROCESS) != FALSE;
  } else {
    for (size_t i = 0; i < tmp.size(); ++i) {
      tmp[i] = static_cast<BYTE>(tmp[i] ^ g_key[i % sizeof(g_key)]);
    }
  }
  if (ok && g_len <= tmp.size()) {
    out->assign(reinterpret_cast<const char*>(tmp.data()), g_len);
  } else {
    ok = false;
  }
  if (!tmp.empty()) SecureZeroMemory(tmp.data(), tmp.size());
  return ok;
}

}  // namespace device_id_store
