#ifndef RUNNER_REMOTE_CONTROL_CHECK_H_
#define RUNNER_REMOTE_CONTROL_CHECK_H_

#include <string>

// 🔒 كشف التحكم عن بُعد (Remote Desktop وأدوات الريموت) — فحصين مستقلين:
//
//  1) جلسة Remote Desktop نفسها: التطبيق شغّال جوّه جلسة ويندوز بعيدة
//     (RDP / Hyper-V Enhanced Session / Citrix ...). الإشارة هنا قطعية وتكلفتها
//     صفر (GetSystemMetrics(SM_REMOTESESSION) + بروتوكول الجلسة من WTS).
//     ⚠️ مابتغطّيش AnyDesk / TeamViewer / Quick Assist لأنهم بيعكسوا الجلسة
//     المحلية (SM_REMOTESESSION بتفضل false فيهم) — دول بيغطّيهم الفحص التاني.
//
//  2) الإدخال المحقون: أدوات الريموت بتتحكم بالماوس عن طريق SendInput /
//     mouse_event، وويندوز بيعلّم الحدث ده بـ LLMHF_INJECTED في الـ low-level
//     hook. بنعدّ ضغطات الماوس/العجلة المحقونة اللي بتحصل وإحنا النافذة
//     الأمامية. إشارة تتعامل كـ "ضعيفة" في Dart (مش حكم قاطع): ماوسات وتعريفات
//     touchpad وأدوات accessibility شرعية ممكن تحقن إدخال.
//     • اللمس والقلم (بصمة MI_WP_SIGNATURE في dwExtraInfo) مستثنيين.
//     • الـ hook بيشتغل في thread مستقل بـ message loop خاص بيه، عشان أي بطء في
//       thread الواجهة ما يعمل lag في ماوس النظام كله.
//     • الكود بيقرا علم الحدث وتوقيته بس — مفيش أي تسجيل لمكان الماوس أو الأزرار.

struct RemoteControlStatus {
  // جلسة بعيدة؟ (SM_REMOTESESSION)
  bool remote_session = false;
  // "console" / "rdp" / "ica" / "other:<n>" / "unknown"
  std::string session_protocol;

  // مراقبة الإدخال المحقون شغّالة فعلًا (الـ hook اتركّب)؟
  bool input_monitor_active = false;
  // عدد ضغطات/عجلة الماوس المحقونة خلال آخر [window_ms] وإحنا النافذة الأمامية.
  int injected_recent = 0;
  // إجمالي المحقون من أول تركيب الـ hook (للتشخيص).
  int injected_total = 0;
};

// [monitor_input]: true = ركّب مراقبة الإدخال لو مش متركّبة (أو سيبها شغّالة)،
// false = شيلها لو كانت متركّبة (الفحص اتقفل من لوحة التحكم).
// [window_ms]: نافذة العدّ بالملّي ثانية.
RemoteControlStatus QueryRemoteControl(bool monitor_input, int window_ms);

#endif  // RUNNER_REMOTE_CONTROL_CHECK_H_
