#include "process_hardening.h"

#include <windows.h>

#include <string>
#include <vector>

namespace {

std::string g_summary;

[[maybe_unused]] std::string Fail(DWORD err) { return "fail:" + std::to_string(err); }

#if HARDEN_DLL_DIRS
// Windows 7 + KB2533623 وما فوق. بنحمّلها ديناميكيًا عشان لو مش موجودة نكمّل.
std::string HardenDllDirs() {
  HMODULE k32 = ::GetModuleHandleW(L"kernel32.dll");
  if (!k32) return Fail(::GetLastError());

  typedef BOOL(WINAPI * SetDefaultDllDirectoriesFn)(DWORD);
  const auto set_default = reinterpret_cast<SetDefaultDllDirectoriesFn>(
      ::GetProcAddress(k32, "SetDefaultDllDirectories"));
  if (!set_default) return Fail(ERROR_PROC_NOT_FOUND);

  // مجلد التطبيق + System32 + المجلدات اللي اتضافت صراحةً. مفيش مجلد العمل
  // الحالي ولا PATH.
  if (!set_default(LOAD_LIBRARY_SEARCH_DEFAULT_DIRS)) {
    return Fail(::GetLastError());
  }
  // إزالة مجلد العمل الحالي من مسار البحث للتحميل بالاسم.
  ::SetDllDirectoryW(L"");
  return "ok";
}
#endif

#if HARDEN_IMAGE_LOAD || HARDEN_EXTENSION_POINTS
typedef BOOL(WINAPI* SetProcessMitigationPolicyFn)(PROCESS_MITIGATION_POLICY,
                                                   PVOID, SIZE_T);

SetProcessMitigationPolicyFn GetSetMitigationPolicy() {
  HMODULE k32 = ::GetModuleHandleW(L"kernel32.dll");
  if (!k32) return nullptr;
  return reinterpret_cast<SetProcessMitigationPolicyFn>(
      ::GetProcAddress(k32, "SetProcessMitigationPolicy"));
}
#endif

#if HARDEN_IMAGE_LOAD
std::string HardenImageLoad() {
  const auto fn = GetSetMitigationPolicy();
  if (!fn) return Fail(ERROR_PROC_NOT_FOUND);
  PROCESS_MITIGATION_IMAGE_LOAD_POLICY policy = {};
  policy.NoRemoteImages = 1;            // مفيش DLL من مسار شبكة
  policy.NoLowMandatoryLabelImages = 1; // مفيش DLL كاتبه عملية low-integrity
  // PreferSystem32Images عمدًا مش مفعّل: التطبيق بيشحن نسخ VC++ runtime جنبه.
  if (!fn(ProcessImageLoadPolicy, &policy, sizeof(policy))) {
    return Fail(::GetLastError());
  }
  return "ok";
}
#endif

#if HARDEN_EXTENSION_POINTS
std::string HardenExtensionPoints() {
  const auto fn = GetSetMitigationPolicy();
  if (!fn) return Fail(ERROR_PROC_NOT_FOUND);
  PROCESS_MITIGATION_EXTENSION_POINT_DISABLE_POLICY policy = {};
  policy.DisableExtensionPoints = 1;
  if (!fn(ProcessExtensionPointDisablePolicy, &policy, sizeof(policy))) {
    return Fail(::GetLastError());
  }
  return "ok";
}
#endif

#if HARDEN_DYNAMIC_CODE
std::string HardenDynamicCode() {
  const auto fn = GetSetMitigationPolicy();
  if (!fn) return Fail(ERROR_PROC_NOT_FOUND);
  PROCESS_MITIGATION_DYNAMIC_CODE_POLICY policy = {};
  policy.ProhibitDynamicCode = 1;
  if (!fn(ProcessDynamicCodePolicy, &policy, sizeof(policy))) {
    return Fail(::GetLastError());
  }
  return "ok";
}
#endif

#if HARDEN_PROCESS_DACL
// DACL بسيط "السماح فقط": SYSTEM كل الصلاحيات، ومستخدم الجلسة الحالي بس
// الاستعلام المحدود + الانتظار + الإنهاء (Task Manager / taskkill بيشتغلوا).
// أي حاجة تانية (قراءة/كتابة الذاكرة، إنشاء thread، تكرار handle...) مش مسموحة
// لأدوات المستخدم العادي. أدوات بصلاحية SeDebugPrivilege بتتجاوز ده — حدّ معروف.
std::string HardenProcessDacl() {
  HANDLE token = nullptr;
  if (!::OpenProcessToken(::GetCurrentProcess(), TOKEN_QUERY, &token)) {
    return Fail(::GetLastError());
  }

  DWORD needed = 0;
  ::GetTokenInformation(token, TokenUser, nullptr, 0, &needed);
  std::vector<BYTE> user_buf(needed ? needed : 1);
  if (!::GetTokenInformation(token, TokenUser, user_buf.data(),
                             static_cast<DWORD>(user_buf.size()), &needed)) {
    const DWORD err = ::GetLastError();
    ::CloseHandle(token);
    return Fail(err);
  }
  ::CloseHandle(token);
  PSID user_sid = reinterpret_cast<TOKEN_USER*>(user_buf.data())->User.Sid;

  BYTE system_sid_buf[SECURITY_MAX_SID_SIZE];
  DWORD system_sid_size = sizeof(system_sid_buf);
  if (!::CreateWellKnownSid(WinLocalSystemSid, nullptr, system_sid_buf,
                            &system_sid_size)) {
    return Fail(::GetLastError());
  }
  PSID system_sid = reinterpret_cast<PSID>(system_sid_buf);

  const DWORD acl_size = sizeof(ACL) +
                         2 * (sizeof(ACCESS_ALLOWED_ACE) - sizeof(DWORD)) +
                         ::GetLengthSid(user_sid) + ::GetLengthSid(system_sid);
  std::vector<BYTE> acl_buf(acl_size);
  PACL acl = reinterpret_cast<PACL>(acl_buf.data());
  if (!::InitializeAcl(acl, acl_size, ACL_REVISION)) return Fail(::GetLastError());

  const DWORD user_mask =
      PROCESS_QUERY_LIMITED_INFORMATION | SYNCHRONIZE | PROCESS_TERMINATE;
  if (!::AddAccessAllowedAce(acl, ACL_REVISION, PROCESS_ALL_ACCESS, system_sid) ||
      !::AddAccessAllowedAce(acl, ACL_REVISION, user_mask, user_sid)) {
    return Fail(::GetLastError());
  }

  SECURITY_DESCRIPTOR sd;
  if (!::InitializeSecurityDescriptor(&sd, SECURITY_DESCRIPTOR_REVISION) ||
      !::SetSecurityDescriptorDacl(&sd, TRUE, acl, FALSE)) {
    return Fail(::GetLastError());
  }
  if (!::SetKernelObjectSecurity(::GetCurrentProcess(),
                                 DACL_SECURITY_INFORMATION, &sd)) {
    return Fail(::GetLastError());
  }
  return "ok";
}
#endif

}  // namespace

std::string ApplyProcessHardening() {
  std::string out;
#if HARDEN_DLL_DIRS
  out += "dll=" + HardenDllDirs();
#else
  out += "dll=off";
#endif
#if HARDEN_IMAGE_LOAD
  out += " img=" + HardenImageLoad();
#else
  out += " img=off";
#endif
#if HARDEN_EXTENSION_POINTS
  out += " ext=" + HardenExtensionPoints();
#else
  out += " ext=off";
#endif
#if HARDEN_PROCESS_DACL
  out += " dacl=" + HardenProcessDacl();
#else
  out += " dacl=off";
#endif
#if HARDEN_DYNAMIC_CODE
  out += " acg=" + HardenDynamicCode();
#else
  out += " acg=off";
#endif
  g_summary = out;
  return out;
}

const std::string& LastHardeningSummary() { return g_summary; }
