#include "app_secret_channel.h"

#include "audio_device.h"
#include "integrity_check.h"
#include "native_checks.h"
#include "process_hardening.h"

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <windows.h>  // SecureZeroMemory

#include <memory>
#include <string>
#include <vector>

// القيمة المُعمّاة (hex) تصل من CMake عبر متغير البيئة APP_SECRET وقت
// البناء (راجع runner/CMakeLists.txt) — نفس آلية GitHub Secret
// WINDOWS_APP_SECRET المستخدمة من قبل، لسه هي هي، غيّر مكانها بس.
#ifndef APP_SECRET_OBFUSCATED_HEX
#define APP_SECRET_OBFUSCATED_HEX ""
#endif

// 🔒 [الجزء 1] مفتاح الـ XOR الخاص بالبناء ده (hex). الـ workflow بيولّده عشوائي
// في كل بناء (راجع windows_build.yml)، فكل إصدار من التطبيق بيستخدم مفتاح
// مختلف، وأي سكربت عام لفك الـ secret من إصدار قديم مش هيشتغل على الجديد.
// لو مش متعرّف (بناء محلي)، بنرجع للمفتاح الثابت kXorKey تحت — وده اللي
// tool/encode_secret.dart بيستخدمه.
#ifndef APP_SECRET_XOR_KEY_HEX
#define APP_SECRET_XOR_KEY_HEX ""
#endif

namespace {

// 🪟 مفتاح XOR ثابت — obfuscation (يمنع ظهور القيمة في `strings` أو قراءة
// عابرة للملف) وليس تشفيرًا حقيقيًا، بنفس المنطق المتفق عليه. غيّره هنا فقط
// لو احتجت (مفيش نسخة مطابقة له في Dart، مفيش حاجة تفضل متزامنة معاه).
const unsigned char kXorKey[] = {
    0x4D, 0x65, 0x64, 0x61, 0x61, 0x64, 0x57, 0x69,
    0x6E, 0x53, 0x65, 0x63, 0x32, 0x30, 0x32, 0x36,
};
const size_t kXorKeyLength = sizeof(kXorKey);

int HexDigit(char c) {
  if (c >= '0' && c <= '9') return c - '0';
  if (c >= 'a' && c <= 'f') return c - 'a' + 10;
  if (c >= 'A' && c <= 'F') return c - 'A' + 10;
  return -1;
}

// بيحوّل نص hex لبايتات. بيرجع false لو النص فاضي أو فردي الطول أو تالف.
bool HexToBytes(const std::string& hex, std::vector<unsigned char>* out) {
  out->clear();
  if (hex.empty() || (hex.size() % 2) != 0) return false;
  out->reserve(hex.size() / 2);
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

// 🔒 [الجزء 1] المفتاح الفعّال: مفتاح وقت البناء لو موجود وسليم، وإلا المفتاح
// الثابت (kXorKey) للتوافق مع البناء المحلي.
std::vector<unsigned char> ActiveXorKey() {
  std::vector<unsigned char> key;
  if (HexToBytes(std::string(APP_SECRET_XOR_KEY_HEX), &key) && !key.empty()) {
    return key;
  }
  return std::vector<unsigned char>(kXorKey, kXorKey + kXorKeyLength);
}

// بيرجع "" لو القيمة مش موجودة أو تالفة — فشل آمن، مش استثناء بيوقف التطبيق.
std::string DecodeAppSecret() {
  const std::string hex(APP_SECRET_OBFUSCATED_HEX);
  if (hex.empty()) return "";

  std::vector<unsigned char> bytes;
  if (!HexToBytes(hex, &bytes)) return "";  // hex تالف

  std::vector<unsigned char> key = ActiveXorKey();
  std::string result;
  result.reserve(bytes.size());
  for (size_t i = 0; i < bytes.size(); i++) {
    result.push_back(static_cast<char>(bytes[i] ^ key[i % key.size()]));
  }

  // 🔒 [حماية الذاكرة - بند 2] مسح النسخ الوسيطة الحساسة (مفتاح الـ XOR
  // الفعّال لهذا البناء + البايتات المُعمّاة) فورًا بعد استخدامها.
  // SecureZeroMemory (بعكس memset العادي) بيضمن إن المترجم مايحذفش
  // العملية دي كـ "غير مجدية" وقت التحسين (optimization) لمجرد إن محدش
  // بيقرا القيمة تاني بعدها.
  if (!key.empty()) {
    SecureZeroMemory(key.data(), key.size());
  }
  if (!bytes.empty()) {
    SecureZeroMemory(bytes.data(), bytes.size());
  }

  return result;
}

}  // namespace

void RegisterAppSecretChannel(flutter::FlutterEngine* engine) {
  auto channel = std::make_unique<
      flutter::MethodChannel<flutter::EncodableValue>>(
      engine->messenger(), "medaad/windows_security",
      &flutter::StandardMethodCodec::GetInstance());

  // الـ channel لازم يفضل حي طول عمر الـ engine (زي أي plugin channel
  // تاني) — تسريب متعمَّد لكائن واحد بعمر التطبيق كله، آمن وعادي تمامًا.
  auto* channel_ptr = channel.release();

  channel_ptr->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
             result) {
        if (call.method_name() == "getAppSecret") {
          std::string secret = DecodeAppSecret();
          result->Success(flutter::EncodableValue(secret));
          // 🔒 [حماية الذاكرة - بند 2] مسح نسخة السر المحلية فورًا بعد
          // إرسالها لـ Dart — بيقلل الوقت اللي يقعد فيه نص صريح في ذاكرة
          // عملية C++ (الناتج اللي اتبعت فعلاً لـ Dart، والسلسلة اللي
          // الـ codec عمل منها نسخته، برّه سيطرتنا هنا — ده تحصين للنسخة
          // المحلية بس، مش ضمان شامل).
          if (!secret.empty()) {
            SecureZeroMemory(&secret[0], secret.size());
          }
        } else if (call.method_name() == "getIntegrityStatus") {
          // 🔒 [المرحلة 1 - بند 1] نتيجة فحص السلامة اللي main.cpp عملها عند
          // البداية — Dart بيبلّغ بيها للسيرفر ومحدّش بيعدّلها من برّه.
          const IntegrityResult& r = LastIntegrityResult();
          const char* status = r.status == IntegrityResult::Status::kOk
                                   ? "ok"
                                   : (r.status ==
                                              IntegrityResult::Status::kFailed
                                          ? "failed"
                                          : "not_configured");
          flutter::EncodableMap map;
          map[flutter::EncodableValue("status")] =
              flutter::EncodableValue(std::string(status));
          map[flutter::EncodableValue("reason")] =
              flutter::EncodableValue(r.reason);
          map[flutter::EncodableValue("detail")] =
              flutter::EncodableValue(r.detail);
          map[flutter::EncodableValue("enforced")] =
              flutter::EncodableValue(INTEGRITY_ENFORCE != 0);
          result->Success(flutter::EncodableValue(map));
        } else if (call.method_name() == "recheckIntegrity") {
          // 🔒 [المرحلة 2 - ٦] فحص سلامة خفيف قبل العمليات الحساسة (راجع
          // RecheckAppIntegrity). نفس شكل نتيجة getIntegrityStatus.
          const IntegrityResult r = RecheckAppIntegrity();
          const char* status = r.status == IntegrityResult::Status::kOk
                                   ? "ok"
                                   : (r.status ==
                                              IntegrityResult::Status::kFailed
                                          ? "failed"
                                          : "not_configured");
          flutter::EncodableMap map;
          map[flutter::EncodableValue("status")] =
              flutter::EncodableValue(std::string(status));
          map[flutter::EncodableValue("reason")] =
              flutter::EncodableValue(r.reason);
          map[flutter::EncodableValue("detail")] =
              flutter::EncodableValue(r.detail);
          map[flutter::EncodableValue("enforced")] =
              flutter::EncodableValue(INTEGRITY_ENFORCE != 0);
          result->Success(flutter::EncodableValue(map));
        } else if (call.method_name() == "runSecurityChecks") {
          // 🔒 [المرحلة 2 - بنود 7 و9] فحوصات native: debugger + الموديولات
          // (DLL غريب / Frida) + VM. الأرجومنت: قايمة أجزاء أسماء DLLs شرعية
          // (من Dart: TamperGuard) تُستثنى من فحص "DLL غير موثوق".
          std::vector<std::string> trusted;
          if (const auto* list =
                  std::get_if<flutter::EncodableList>(call.arguments())) {
            for (const auto& v : *list) {
              if (const auto* s = std::get_if<std::string>(&v)) {
                trusted.push_back(*s);
              }
            }
          }
          const NativeCheckResult r = RunNativeChecks(trusted);
          flutter::EncodableMap map;
          map[flutter::EncodableValue("debugger")] =
              flutter::EncodableValue(r.debugger);
          map[flutter::EncodableValue("debuggerSignal")] =
              flutter::EncodableValue(r.debugger_signal);
          map[flutter::EncodableValue("frida")] =
              flutter::EncodableValue(r.frida);
          map[flutter::EncodableValue("fridaModule")] =
              flutter::EncodableValue(r.frida_module);
          map[flutter::EncodableValue("untrustedName")] =
              flutter::EncodableValue(r.untrusted_name);
          map[flutter::EncodableValue("untrustedPath")] =
              flutter::EncodableValue(r.untrusted_path);
          map[flutter::EncodableValue("moduleCount")] =
              flutter::EncodableValue(static_cast<int32_t>(r.module_count));
          map[flutter::EncodableValue("vmSignal")] =
              flutter::EncodableValue(r.vm_signal);
          // 🔒 [المرحلة 2 - ٢ و٣] hooks + مناطق الذاكرة القابلة للتنفيذ.
          map[flutter::EncodableValue("hookSignal")] =
              flutter::EncodableValue(r.hook_signal);
          map[flutter::EncodableValue("execPrivate")] =
              flutter::EncodableValue(static_cast<int32_t>(r.exec_private_regions));
          map[flutter::EncodableValue("rwxPrivate")] =
              flutter::EncodableValue(static_cast<int32_t>(r.rwx_private_regions));
          map[flutter::EncodableValue("rwxPrivateKb")] =
              flutter::EncodableValue(static_cast<int32_t>(r.rwx_private_kb));
          result->Success(flutter::EncodableValue(map));
        } else if (call.method_name() == "getHardwareFingerprint") {
          // 🔒 [المرحلة 2 - بند 10] SHA-256 مملّح لكل عنصر عتاد (مفيش قيم خام).
          const HardwareFingerprint fp = GetHardwareFingerprint();
          flutter::EncodableMap map;
          map[flutter::EncodableValue("machineGuid")] =
              flutter::EncodableValue(fp.machine_guid);
          map[flutter::EncodableValue("smbiosUuid")] =
              flutter::EncodableValue(fp.smbios_uuid);
          map[flutter::EncodableValue("diskSerial")] =
              flutter::EncodableValue(fp.disk_serial);
          map[flutter::EncodableValue("composite")] =
              flutter::EncodableValue(fp.composite);
          result->Success(flutter::EncodableValue(map));
        } else if (call.method_name() == "getDefaultAudioOutput") {
          result->Success(flutter::EncodableValue(DefaultAudioOutputName()));
        } else if (call.method_name() == "getHardeningStatus") {
          // 🔒 [المرحلة 2 - بند 8] ملخص إعدادات التحصين اللي اتطبّقت.
          result->Success(flutter::EncodableValue(LastHardeningSummary()));
        } else {
          result->NotImplemented();
        }
      });
}
