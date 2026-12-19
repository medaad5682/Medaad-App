#include "app_secret_channel.h"

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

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

  const std::vector<unsigned char> key = ActiveXorKey();
  std::string result;
  result.reserve(bytes.size());
  for (size_t i = 0; i < bytes.size(); i++) {
    result.push_back(static_cast<char>(bytes[i] ^ key[i % key.size()]));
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
          result->Success(flutter::EncodableValue(DecodeAppSecret()));
        } else {
          result->NotImplemented();
        }
      });
}
