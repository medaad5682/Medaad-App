#include "remote_control_check.h"

#include <windows.h>
#include <wtsapi32.h>

#include <atomic>
#include <mutex>
#include <string>
#include <thread>

namespace {

// ── إعدادات ثابتة ────────────────────────────────────────────────────────────

// حلقة بتحتفظ بآخر [kRingSize] حدث محقون (توقيت بس). كفاية جدًا: الـ Dart بيقرر
// العتبة (أقل بكتير من 128) على نافذة 60 ثانية.
constexpr int kRingSize = 128;

// اللمس والقلم بيتحوّلوا لأحداث ماوس "محقونة" من ويندوز نفسه، وبيتعلّموا بالبصمة
// دي في dwExtraInfo (MI_WP_SIGNATURE). مش ريموت، فبنستثنيهم.
constexpr ULONG_PTR kPenTouchMask = 0xFFFFFF00;
constexpr ULONG_PTR kPenTouchSignature = 0xFF515700;

// ── الحالة (lock-free عشان الـ hook ما يستناش أي حاجة) ────────────────────────

std::atomic<ULONGLONG> g_times[kRingSize];  // static storage = مصفّر
std::atomic<unsigned> g_head{0};
std::atomic<int> g_total{0};

std::atomic<bool> g_active{false};   // الـ hook اتركّب فعلًا
std::atomic<DWORD> g_thread_id{0};   // thread الـ hook (بعد ما الـ queue اتعملت)
DWORD g_own_pid = 0;

std::mutex g_lifecycle_mutex;        // بيحمي بدء/إيقاف الـ thread بس
std::thread g_thread;
HANDLE g_ready = nullptr;            // بيتسيّن لما محاولة التركيب تخلص (نجحت/فشلت)

// ── الـ hook ─────────────────────────────────────────────────────────────────

bool IsOwnProcessForeground() {
  const HWND fg = ::GetForegroundWindow();
  if (fg == nullptr) return false;
  DWORD pid = 0;
  ::GetWindowThreadProcessId(fg, &pid);
  return pid != 0 && pid == g_own_pid;
}

LRESULT CALLBACK MouseHookProc(int code, WPARAM wparam, LPARAM lparam) {
  if (code == HC_ACTION && lparam != 0) {
    switch (wparam) {
      case WM_LBUTTONDOWN:
      case WM_RBUTTONDOWN:
      case WM_MBUTTONDOWN:
      case WM_XBUTTONDOWN:
      case WM_MOUSEWHEEL:
      case WM_MOUSEHWHEEL: {
        const auto* info = reinterpret_cast<const MSLLHOOKSTRUCT*>(lparam);
        const bool injected =
            (info->flags & (LLMHF_INJECTED | LLMHF_LOWER_IL_INJECTED)) != 0;
        const bool pen_or_touch =
            (info->dwExtraInfo & kPenTouchMask) == kPenTouchSignature;
        if (injected && !pen_or_touch && IsOwnProcessForeground()) {
          const unsigned idx =
              g_head.fetch_add(1, std::memory_order_relaxed) % kRingSize;
          g_times[idx].store(::GetTickCount64(), std::memory_order_relaxed);
          g_total.fetch_add(1, std::memory_order_relaxed);
        }
        break;
      }
      default:
        break;
    }
  }
  // ⚠️ دايمًا نكمّل السلسلة: إحنا مراقبة بس، مش بنبلع ولا بنعدّل أي حدث.
  return ::CallNextHookEx(nullptr, code, wparam, lparam);
}

void HookThreadMain() {
  // بنعمل message queue للـ thread قبل ما نعلن عنه (عشان PostThreadMessage ينجح).
  MSG msg;
  ::PeekMessageW(&msg, nullptr, WM_USER, WM_USER, PM_NOREMOVE);

  HHOOK hook = ::SetWindowsHookExW(WH_MOUSE_LL, MouseHookProc,
                                   ::GetModuleHandleW(nullptr), 0);
  if (hook == nullptr) {
    g_active.store(false);
    g_thread_id.store(0);
    ::SetEvent(g_ready);
    return;
  }
  g_thread_id.store(::GetCurrentThreadId());
  g_active.store(true);
  ::SetEvent(g_ready);

  while (::GetMessageW(&msg, nullptr, 0, 0) > 0) {
    ::TranslateMessage(&msg);
    ::DispatchMessageW(&msg);
  }

  ::UnhookWindowsHookEx(hook);
  g_active.store(false);
  g_thread_id.store(0);
}

void StartInputMonitor() {
  std::lock_guard<std::mutex> lock(g_lifecycle_mutex);
  if (g_ready == nullptr) {
    g_ready = ::CreateEventW(nullptr, TRUE, FALSE, nullptr);  // singleton بعمر العملية
    if (g_ready == nullptr) return;
  }
  g_own_pid = ::GetCurrentProcessId();

  if (g_thread.joinable()) {
    if (g_active.load()) return;  // شغّال بالفعل
    // thread قديم: يا إما لسه بيحاول يركّب، يا إما فشل وخرج. نستنى نتيجته.
    ::WaitForSingleObject(g_ready, 2000);
    if (g_active.load()) return;
    g_thread.join();
  }

  ::ResetEvent(g_ready);
  try {
    g_thread = std::thread(HookThreadMain);
  } catch (...) {
    return;  // fail-open: مفيش مراقبة إدخال، والباقي شغّال
  }
  ::WaitForSingleObject(g_ready, 1000);
}

void StopInputMonitor() {
  std::lock_guard<std::mutex> lock(g_lifecycle_mutex);
  if (!g_thread.joinable()) return;
  // نتأكد إن محاولة التركيب خلصت قبل ما نقرا thread id.
  if (g_ready != nullptr) ::WaitForSingleObject(g_ready, 2000);
  const DWORD tid = g_thread_id.load();
  if (tid != 0) ::PostThreadMessageW(tid, WM_QUIT, 0, 0);
  g_thread.join();
}

// ── الجلسة البعيدة ────────────────────────────────────────────────────────────

// 0 = console، 1 = ICA (Citrix)، 2 = RDP، -1 = مش متاح.
int QuerySessionProtocol() {
  LPWSTR buffer = nullptr;
  DWORD bytes = 0;
  if (!::WTSQuerySessionInformationW(WTS_CURRENT_SERVER_HANDLE,
                                     WTS_CURRENT_SESSION, WTSClientProtocolType,
                                     &buffer, &bytes) ||
      buffer == nullptr) {
    return -1;
  }
  int proto = -1;
  if (bytes >= sizeof(USHORT)) {
    proto = static_cast<int>(*reinterpret_cast<USHORT*>(buffer));
  }
  ::WTSFreeMemory(buffer);
  return proto;
}

std::string ProtocolName(int proto) {
  switch (proto) {
    case 0:
      return "console";
    case 1:
      return "ica";
    case 2:
      return "rdp";
    case -1:
      return "unknown";
    default:
      return "other:" + std::to_string(proto);
  }
}

int CountRecentInjected(int window_ms) {
  const ULONGLONG now = ::GetTickCount64();
  const ULONGLONG window = window_ms > 0 ? static_cast<ULONGLONG>(window_ms) : 0;
  int n = 0;
  for (int i = 0; i < kRingSize; i++) {
    const ULONGLONG t = g_times[i].load(std::memory_order_relaxed);
    if (t != 0 && now >= t && now - t <= window) n++;
  }
  return n;
}

}  // namespace

RemoteControlStatus QueryRemoteControl(bool monitor_input, int window_ms) {
  RemoteControlStatus s;

  // 1) الجلسة البعيدة. SM_REMOTESESSION هي الأساس (بتغطّي RDP وCitrix وجلسات
  // Hyper-V المحسّنة)، وبروتوكول WTS بيزوّد الاسم للتقرير وإشارة تانية مستقلة.
  const int proto = QuerySessionProtocol();
  s.session_protocol = ProtocolName(proto);
  s.remote_session = (::GetSystemMetrics(SM_REMOTESESSION) != 0) ||
                     proto == 1 || proto == 2;

  // 2) الإدخال المحقون.
  if (monitor_input) {
    StartInputMonitor();
  } else {
    StopInputMonitor();
  }
  s.input_monitor_active = g_active.load();
  s.injected_recent = CountRecentInjected(window_ms);
  s.injected_total = g_total.load();
  return s;
}
