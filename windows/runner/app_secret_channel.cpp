#include "app_secret_channel.h"

#include "audio_device.h"
#include "device_id_store.h"
#include "integrity_check.h"
#include "native_checks.h"
#include "process_hardening.h"
#include "display_check.h"
#include "remote_control_check.h"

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

void ZeroString(std::string* s) {
  if (s && !s->empty()) SecureZeroMemory(&(*s)[0], s->size());
}

// بيمسح محتوى كل الـ strings الموجودة كقيم في الـ map (النسخة اللي الـ codec
// خلص منها بعد Success). النسخ اللي الـ codec بيعملها داخليًا برّه سيطرتنا.
void ZeroStringsIn(flutter::EncodableMap* m) {
  if (m == nullptr) return;
  for (auto& kv : *m) {
    if (auto* s = std::get_if<std::string>(&kv.second)) ZeroString(s);
  }
}

bool MapBool(const flutter::EncodableMap& m, const char* key, bool fallback) {
  auto it = m.find(flutter::EncodableValue(std::string(key)));
  if (it == m.end()) return fallback;
  if (const auto* b = std::get_if<bool>(&it->second)) return *b;
  return fallback;
}

int MapInt(const flutter::EncodableMap& m, const char* key, int fallback) {
  auto it = m.find(flutter::EncodableValue(std::string(key)));
  if (it == m.end()) return fallback;
  if (const auto* i = std::get_if<int32_t>(&it->second)) return *i;
  if (const auto* l = std::get_if<int64_t>(&it->second)) {
    return static_cast<int>(*l);
  }
  return fallback;
}

std::string MapString(const flutter::EncodableMap& m, const char* key) {
  auto it = m.find(flutter::EncodableValue(std::string(key)));
  if (it == m.end()) return std::string();
  if (const auto* s = std::get_if<std::string>(&it->second)) return *s;
  return std::string();
}

// 🔒 [إبلاغ فوري بالـ hook] الـ MethodChannel لازم يتنادى من thread الـplatform
// بس، والـwatchdog thread تاني. فبنعمل message-only window على thread الـplatform
// (هنا، من OnCreate)، والـwatchdog بيعمل PostMessage ليها (آمن من أي thread)،
// والـ WndProc بتنادي Dart بـ "onHookLatched". لو الـwindow فشلت، الفحص الدوري
// لسه بيلقط الـlatch (٤–٧ ثواني) — يعني أسوأ حاجة نرجع لسلوك قبل التعديل.
flutter::MethodChannel<flutter::EncodableValue>* g_channel = nullptr;
HWND g_notify_hwnd = nullptr;
constexpr UINT kMsgHookLatched = WM_APP + 0x4C1;
const wchar_t kNotifyClass[] = L"MedaadHookNotifyWnd";

LRESULT CALLBACK NotifyWndProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
  if (msg == kMsgHookLatched) {
    if (g_channel) g_channel->InvokeMethod("onHookLatched", nullptr);
    return 0;
  }
  return ::DefWindowProcW(hwnd, msg, wp, lp);
}

// بيتنادى من أي thread (watchdog / بوابة السر). خفيف وغير blocking.
void NotifyHookLatched() {
  const HWND h = g_notify_hwnd;
  if (h) ::PostMessageW(h, kMsgHookLatched, 0, 0);
}

void CreateHookNotifyWindow() {
  if (g_notify_hwnd) return;
  WNDCLASSW wc = {};
  wc.lpfnWndProc = NotifyWndProc;
  wc.hInstance = ::GetModuleHandleW(nullptr);
  wc.lpszClassName = kNotifyClass;
  ::RegisterClassW(&wc);  // لو متسجّل قبل كده بيفشل بهدوء (طبيعي)
  g_notify_hwnd = ::CreateWindowExW(0, kNotifyClass, L"", 0, 0, 0, 0, 0,
                                    HWND_MESSAGE, nullptr, wc.hInstance,
                                    nullptr);
  if (g_notify_hwnd) SetHookLatchNotifier(&NotifyHookLatched);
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
  g_channel = channel_ptr;
  CreateHookNotifyWindow();

  channel_ptr->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
             result) {
        if (call.method_name() == "getAppSecret") {
          // 🔒 [تقوية فحص الـ hooks] فحص hooks فوري قبل ما السر يتفك. لو فيه hook
          // مسجّل *و* api_hook مفعّل للحجب، بنرجّع سر فاضي (السيرفر هيرفض) بدل
          // ما نسلّمه لعملية متعمول عليها hook. في وضع المراقبة دايمًا بيتفك.
          std::string secret;
          if (HookGateAllowsSecret()) secret = DecodeAppSecret();
          result->Success(flutter::EncodableValue(secret));
          // 🔒 [حماية الذاكرة - بند 2] مسح نسخة السر المحلية فورًا بعد
          // إرسالها لـ Dart — بيقلل الوقت اللي يقعد فيه نص صريح في ذاكرة
          // عملية C++ (الناتج اللي اتبعت فعلاً لـ Dart، والسلسلة اللي
          // الـ codec عمل منها نسخته، برّه سيطرتنا هنا — ده تحصين للنسخة
          // المحلية بس، مش ضمان شامل).
          if (!secret.empty()) {
            SecureZeroMemory(&secret[0], secret.size());
          }
        } else if (call.method_name() == "getRequestHeaders") {
          // 🔒 [حماية الذاكرة] نداء واحد بيرجّع x-app-secret (+ x-device-id لو
          // اتطلب واتفعّل) بدل نداءات منفصلة. كل نسخة محلية بنمسحها فورًا.
          // الأرجومنت: bool withDeviceId.
          bool with_device_id = false;
          if (const auto* b = std::get_if<bool>(call.arguments())) {
            with_device_id = *b;
          }
          flutter::EncodableMap map;
          std::string secret;
          if (HookGateAllowsSecret()) secret = DecodeAppSecret();  // راجع getAppSecret
          map[flutter::EncodableValue(std::string("x-app-secret"))] =
              flutter::EncodableValue(secret);
          ZeroString(&secret);
          if (with_device_id) {
            std::string id;
            if (device_id_store::Get(&id) && !id.empty()) {
              map[flutter::EncodableValue(std::string("x-device-id"))] =
                  flutter::EncodableValue(id);
            }
            ZeroString(&id);
          }
          flutter::EncodableValue payload(map);
          result->Success(payload);
          if (auto* m = std::get_if<flutter::EncodableMap>(&payload)) {
            ZeroStringsIn(m);
          }
          ZeroStringsIn(&map);
        } else if (call.method_name() == "ensureDeviceId") {
          // 🔒 بيحسب معرّف الجهاز من العتاد (مرة واحدة) ويخزّنه مشفّر هنا.
          // مابيرجّعش المعرّف نفسه — بس هل هو فعّال ومصدره.
          device_id_store::EnsureFromHardware();
          flutter::EncodableMap map;
          map[flutter::EncodableValue(std::string("active"))] =
              flutter::EncodableValue(device_id_store::HasId());
          map[flutter::EncodableValue(std::string("source"))] =
              flutter::EncodableValue(device_id_store::Source());
          result->Success(flutter::EncodableValue(map));
        } else if (call.method_name() == "getDeviceId") {
          // بيرجّع المعرّف (نص صريح لحظة النداء بس) أو "" لو مش متاح.
          std::string id;
          if (!device_id_store::Get(&id)) id.clear();
          flutter::EncodableValue payload(id);
          result->Success(payload);
          if (auto* s = std::get_if<std::string>(&payload)) ZeroString(s);
          ZeroString(&id);
        } else if (call.method_name() == "setFallbackId") {
          // معرّف احتياطي حسبته Dart (legacy / عشوائي) — بيتخزّن مشفّر لو مفيش
          // معرّف من العتاد. الأرجومنت: {id, source}.
          std::string id;
          std::string source;
          if (const auto* m =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            id = MapString(*m, "id");
            source = MapString(*m, "source");
          }
          const bool ok = device_id_store::SetFallback(id, source);
          ZeroString(&id);
          result->Success(flutter::EncodableValue(ok));
        } else if (call.method_name() == "ensurePersistedId") {
          // 🔒 آخر حل ثابت لمعرّف الجهاز (DPAPI + HKCU) لو العتاد والـ registry
          // فشلوا. بدل أي معرّف عشوائي لكل تشغيل. بيرجّع bool.
          result->Success(flutter::EncodableValue(
              device_id_store::EnsurePersistedFallback()));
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
          map[flutter::EncodableValue("hookInfo")] =
              flutter::EncodableValue(r.hook_info);
          map[flutter::EncodableValue("hookSignalOwners")] =
              flutter::EncodableValue(r.hook_signal_owners);
          map[flutter::EncodableValue("hookInfoOwners")] =
              flutter::EncodableValue(r.hook_info_owners);
          map[flutter::EncodableValue("hookLatchedOwners")] =
              flutter::EncodableValue(r.hook_latched_owners);
          // 🔒 [تقوية فحص الـ hooks] latch دايم + نبض المراقب المستمر.
          map[flutter::EncodableValue("hookLatched")] =
              flutter::EncodableValue(r.hook_latched);
          map[flutter::EncodableValue("hookLatchedHits")] =
              flutter::EncodableValue(static_cast<int32_t>(r.hook_latched_hits));
          map[flutter::EncodableValue("hookWatchdogActive")] =
              flutter::EncodableValue(r.hook_watchdog_active);
          map[flutter::EncodableValue("hookWatchdogBeat")] =
              flutter::EncodableValue(static_cast<int32_t>(r.hook_watchdog_beat));
          map[flutter::EncodableValue("execPrivate")] =
              flutter::EncodableValue(static_cast<int32_t>(r.exec_private_regions));
          map[flutter::EncodableValue("rwxPrivate")] =
              flutter::EncodableValue(static_cast<int32_t>(r.rwx_private_regions));
          map[flutter::EncodableValue("rwxPrivateKb")] =
              flutter::EncodableValue(static_cast<int32_t>(r.rwx_private_kb));
          // 🔒 [إضافة] thread بعنوان بداية برّه أي موديول معروف (manual-mapped
          // code، زي حقن Frida الافتراضي).
          map[flutter::EncodableValue("foreignThreadSignal")] =
              flutter::EncodableValue(r.foreign_thread_signal);
          map[flutter::EncodableValue("foreignThreadPath")] =
              flutter::EncodableValue(r.foreign_thread_path);
          map[flutter::EncodableValue("foreignThreadLatched")] =
              flutter::EncodableValue(r.foreign_thread_latched);
          map[flutter::EncodableValue("handleHolders")] =
              flutter::EncodableValue(static_cast<int32_t>(r.handle_holders));
          map[flutter::EncodableValue("handleHoldersFirst")] =
              flutter::EncodableValue(r.handle_holders_first);
          map[flutter::EncodableValue("handleHoldersInfo")] =
              flutter::EncodableValue(r.handle_holders_info);
          // 🔒 [بند 3] عيّنة RIP/EIP الحيّة (مؤكَّدة / أول رصد).
          map[flutter::EncodableValue("liveRipSignal")] =
              flutter::EncodableValue(r.live_rip_signal);
          map[flutter::EncodableValue("liveRipPending")] =
              flutter::EncodableValue(r.live_rip_pending);
          // 🔒 [تطوير ١] لقطة من حالة LdrRegisterDllNotification (مسجّلة من
          // main()، مستقلة تمامًا عن توقيت الفحص الدوري ده).
          map[flutter::EncodableValue("dllNotifyUntrustedName")] =
              flutter::EncodableValue(r.dll_notify_untrusted_name);
          map[flutter::EncodableValue("dllNotifyUntrustedPath")] =
              flutter::EncodableValue(r.dll_notify_untrusted_path);
          map[flutter::EncodableValue("dllNotifyUntrustedCount")] =
              flutter::EncodableValue(
                  static_cast<int32_t>(r.dll_notify_untrusted_count));
          map[flutter::EncodableValue("dllNotifyTotalCount")] =
              flutter::EncodableValue(
                  static_cast<int32_t>(r.dll_notify_total_count));
          map[flutter::EncodableValue("dllNotifyActive")] =
              flutter::EncodableValue(r.dll_notify_active);
          // 🔒 بصمة مجموعة DLLs (مؤيّد ضعيف) + latch الـ threads في MAPPED تنفيذية
          // (مراقبة فقط افتراضيًا). راجع native_checks.h.
          map[flutter::EncodableValue("dllGroupHit")] =
              flutter::EncodableValue(r.dll_group_hit);
          map[flutter::EncodableValue("mappedLatchedThread")] =
              flutter::EncodableValue(r.mapped_latched_thread);
          // 🔒 [تطوير ٢] العملية الأب — إشارة مؤيّدة بس (راجع التعليق في
          // native_checks.h وsecurity_monitor.dart).
          map[flutter::EncodableValue("parentProcessName")] =
              flutter::EncodableValue(r.parent_process_name);
          map[flutter::EncodableValue("parentProcessPath")] =
              flutter::EncodableValue(r.parent_process_path);
          map[flutter::EncodableValue("parentProcessSuspicious")] =
              flutter::EncodableValue(r.parent_process_suspicious);
          map[flutter::EncodableValue("parentProcessUnknown")] =
              flutter::EncodableValue(r.parent_process_unknown);
          map[flutter::EncodableValue("parentProcessNotAllowed")] =
              flutter::EncodableValue(r.parent_process_not_allowed);
          // 🔒 [المرحلة ٠] تشخيص + [المرحلة ١] الفحوصات البنيوية (structural_checks.h).
          map[flutter::EncodableValue("foreignThreadDiag")] =
              flutter::EncodableValue(r.foreign_thread_diag);
          map[flutter::EncodableValue("buildId")] =
              flutter::EncodableValue(r.build_id);
          map[flutter::EncodableValue("structuralActive")] =
              flutter::EncodableValue(r.structural_active);
          map[flutter::EncodableValue("structuralBeat")] =
              flutter::EncodableValue(static_cast<int32_t>(r.structural_beat));
          map[flutter::EncodableValue("nonImageExecAllocs")] =
              flutter::EncodableValue(static_cast<int32_t>(r.nonimage_exec_allocs));
          map[flutter::EncodableValue("nonImageExecKb")] =
              flutter::EncodableValue(static_cast<int32_t>(r.nonimage_exec_kb));
          map[flutter::EncodableValue("mappedExecAllocs")] =
              flutter::EncodableValue(static_cast<int32_t>(r.mapped_exec_allocs));
          map[flutter::EncodableValue("mappedExecKb")] =
              flutter::EncodableValue(static_cast<int32_t>(r.mapped_exec_kb));
          map[flutter::EncodableValue("peNonImageExec")] =
              flutter::EncodableValue(static_cast<int32_t>(r.pe_nonimage_exec));
          map[flutter::EncodableValue("peNonImageFirst")] =
              flutter::EncodableValue(r.pe_nonimage_first);
          map[flutter::EncodableValue("fridaThreadNames")] =
              flutter::EncodableValue(static_cast<int32_t>(r.frida_thread_names));
          map[flutter::EncodableValue("fridaThreadNamesFirst")] =
              flutter::EncodableValue(r.frida_thread_names_first);
          map[flutter::EncodableValue("fridaPipes")] =
              flutter::EncodableValue(static_cast<int32_t>(r.frida_pipes));
          map[flutter::EncodableValue("exportHooks")] =
              flutter::EncodableValue(r.export_hooks);
          map[flutter::EncodableValue("exportHooksCount")] =
              flutter::EncodableValue(static_cast<int32_t>(r.export_hooks_count));
          map[flutter::EncodableValue("exportHooksInfo")] =
              flutter::EncodableValue(static_cast<int32_t>(r.export_hooks_info));
          map[flutter::EncodableValue("textMismatch")] =
              flutter::EncodableValue(r.text_mismatch);
          map[flutter::EncodableValue("textMismatchCount")] =
              flutter::EncodableValue(static_cast<int32_t>(r.text_mismatch_count));
          map[flutter::EncodableValue("structuralDiag")] =
              flutter::EncodableValue(r.structural_diag);
          map[flutter::EncodableValue("structuralDetail")] =
              flutter::EncodableValue(r.structural_detail);
          result->Success(flutter::EncodableValue(map));
        } else if (call.method_name() == "scanExecPrivate") {
          // 🔒 [بند 2] مسح خفيف لمناطق الذاكرة الخاصة القابلة للتنفيذ بس (بيتنادى
          // من timer سريع في Dart، فمفيش أي فحص تاني هنا).
          const ExecPrivateCounts c = QuickScanExecutablePrivate();
          flutter::EncodableMap map;
          map[flutter::EncodableValue("execPrivate")] =
              flutter::EncodableValue(static_cast<int32_t>(c.exec_regions));
          map[flutter::EncodableValue("rwxPrivate")] =
              flutter::EncodableValue(static_cast<int32_t>(c.rwx_regions));
          map[flutter::EncodableValue("rwxPrivateKb")] =
              flutter::EncodableValue(static_cast<int32_t>(c.rwx_kb));
          result->Success(flutter::EncodableValue(map));
        } else if (call.method_name() == "setHookEnforced") {
          // 🔒 Dart بيبلّغ هل api_hook مفعّل للحجب (راجع HookGateAllowsSecret).
          bool enforced = false;
          if (const auto* b = std::get_if<bool>(call.arguments())) {
            enforced = *b;
          }
          SetHookEnforced(enforced);
          result->Success(flutter::EncodableValue(true));
        } else if (call.method_name() == "updateDllMonitorMarkers") {
          // 🔒 [تطوير ١] Dart بيتصل بالميثود ده مرة واحدة بس بعد ما
          // TamperGuard.trustedModuleMarkers يبقى متاح (أول فتحة)، عشان
          // يقفل الفجوة القصيرة اللي الإشعار الفوري كان شغّال فيها بقايمة
          // فاضية (من وقت RegisterDllLoadMonitor({}) في main() لحد هنا).
          std::vector<std::string> trusted;
          if (const auto* list =
                  std::get_if<flutter::EncodableList>(call.arguments())) {
            for (const auto& v : *list) {
              if (const auto* s = std::get_if<std::string>(&v)) {
                trusted.push_back(*s);
              }
            }
          }
          UpdateDllMonitorMarkers(trusted);
          result->Success(flutter::EncodableValue(true));
        } else if (call.method_name() == "getRemoteControlStatus") {
          // 🔒 كشف التحكم عن بُعد: جلسة Remote Desktop + الإدخال المحقون
          // (راجع remote_control_check.h). الأرجومنت: {monitorInput: bool,
          // windowMs: int}. monitorInput=false بيشيل مراقبة الإدخال (الفحص
          // اتقفل من لوحة التحكم).
          bool monitor_input = false;
          int window_ms = 60000;
          if (const auto* m =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            monitor_input = MapBool(*m, "monitorInput", false);
            window_ms = MapInt(*m, "windowMs", 60000);
          }
          if (window_ms < 1000) window_ms = 1000;
          if (window_ms > 600000) window_ms = 600000;
          const RemoteControlStatus r = QueryRemoteControl(monitor_input, window_ms);
          flutter::EncodableMap map;
          map[flutter::EncodableValue("remoteSession")] =
              flutter::EncodableValue(r.remote_session);
          map[flutter::EncodableValue("sessionProtocol")] =
              flutter::EncodableValue(r.session_protocol);
          map[flutter::EncodableValue("inputMonitorActive")] =
              flutter::EncodableValue(r.input_monitor_active);
          map[flutter::EncodableValue("injectedRecent")] =
              flutter::EncodableValue(static_cast<int32_t>(r.injected_recent));
          map[flutter::EncodableValue("injectedTotal")] =
              flutter::EncodableValue(static_cast<int32_t>(r.injected_total));
          result->Success(flutter::EncodableValue(map));
        } else if (call.method_name() == "getDisplayStatus") {
          // 🔒 كشف أي شاشة إضافية (HDMI / بروجكتر / Duplicate): عدد مسارات العرض
          // النشطة فقط (راجع display_check.h). ok=false = مفيش حكم (fail-open).
          const DisplayStatus d = QueryDisplays();
          flutter::EncodableMap map;
          map[flutter::EncodableValue("ok")] = flutter::EncodableValue(d.ok);
          map[flutter::EncodableValue("activeCount")] =
              flutter::EncodableValue(static_cast<int32_t>(d.active_paths));
          map[flutter::EncodableValue("cloned")] =
              flutter::EncodableValue(d.cloned);
          map[flutter::EncodableValue("types")] =
              flutter::EncodableValue(d.types);
          map[flutter::EncodableValue("internalOff")] =
              flutter::EncodableValue(d.internal_off);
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
        } else if (call.method_name() == "getDefaultAudioFormat") {
          // 🔊 الـ Default Format الحقيقي للجهاز (PKEY_AudioEngine_DeviceFormat).
          // null = القراءة فشلت → Dart بيرجع لقايمة البروفايلات الثابتة.
          const AudioDeviceFormat f = DefaultAudioDeviceFormat();
          if (!f.valid) {
            result->Success();
          } else {
            flutter::EncodableMap map;
            map[flutter::EncodableValue("channels")] =
                flutter::EncodableValue(static_cast<int32_t>(f.channels));
            map[flutter::EncodableValue("sampleRate")] =
                flutter::EncodableValue(static_cast<int32_t>(f.sample_rate));
            map[flutter::EncodableValue("bits")] =
                flutter::EncodableValue(static_cast<int32_t>(f.bits));
            map[flutter::EncodableValue("validBits")] =
                flutter::EncodableValue(static_cast<int32_t>(f.valid_bits));
            map[flutter::EncodableValue("isFloat")] =
                flutter::EncodableValue(f.is_float);
            result->Success(flutter::EncodableValue(map));
          }
        } else if (call.method_name() == "getHardeningStatus") {
          // 🔒 [المرحلة 2 - بند 8] ملخص إعدادات التحصين اللي اتطبّقت.
          result->Success(flutter::EncodableValue(LastHardeningSummary()));
        } else {
          result->NotImplemented();
        }
      });
}
