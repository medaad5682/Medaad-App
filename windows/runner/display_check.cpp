#include "display_check.h"

#include <windows.h>

#include <cstdint>
#include <string>
#include <vector>

namespace {

// أسماء أنواع المخارج (DISPLAYCONFIG_VIDEO_OUTPUT_TECHNOLOGY). بنستخدم القيم
// الرقمية مباشرة عشان الكود يتبني على أي إصدار SDK (بعض الأنواع الأحدث مش
// معرّفة في SDK القديم).
const char* TechName(UINT32 t) {
  switch (t) {
    case 0:
      return "vga";
    case 1:
      return "svideo";
    case 2:
      return "composite";
    case 3:
      return "component";
    case 4:
      return "dvi";
    case 5:
      return "hdmi";
    case 6:
      return "lvds";
    case 8:
      return "djpn";
    case 9:
      return "sdi";
    case 10:
      return "dp";
    case 11:
      return "dp_embedded";
    case 12:
      return "udi";
    case 13:
      return "udi_embedded";
    case 14:
      return "sdtv";
    case 15:
      return "miracast";
    case 16:
      return "indirect_wired";
    case 17:
      return "indirect_virtual";
    case 18:
      return "dp_usb";
    case 0x80000000u:
      return "internal";
    case 0xFFFFFFFFu:
      return "other";
    default:
      return "unknown";
  }
}

bool SameSource(const DISPLAYCONFIG_PATH_INFO& a,
                const DISPLAYCONFIG_PATH_INFO& b) {
  return a.sourceInfo.id == b.sourceInfo.id &&
         a.sourceInfo.adapterId.LowPart == b.sourceInfo.adapterId.LowPart &&
         a.sourceInfo.adapterId.HighPart == b.sourceInfo.adapterId.HighPart;
}

// أنواع المخارج الداخلية (شاشة اللابتوب / All-in-One): INTERNAL, LVDS,
// DISPLAYPORT_EMBEDDED, UDI_EMBEDDED.
bool IsInternalTech(UINT32 t) {
  return t == 0x80000000u || t == 6 || t == 11 || t == 13;
}

// الأنواع اللي بتعني شاشة خارجية/لاسلكية/افتراضية (أي حاجة مش داخلية).
bool IsInternalPath(const DISPLAYCONFIG_PATH_INFO& p) {
  return IsInternalTech(static_cast<UINT32>(p.targetInfo.outputTechnology));
}

bool SameTarget(const DISPLAYCONFIG_PATH_INFO& a,
                const DISPLAYCONFIG_PATH_INFO& b) {
  return a.targetInfo.id == b.targetInfo.id &&
         a.targetInfo.adapterId.LowPart == b.targetInfo.adapterId.LowPart &&
         a.targetInfo.adapterId.HighPart == b.targetInfo.adapterId.HighPart;
}

// بيجيب مسارات العرض بالـ flags المطلوبة (QDC_ONLY_ACTIVE_PATHS أو
// QDC_ALL_PATHS). true = نجح (حتى لو 0 مسارات). false = مفيش حكم.
// ممكن إعدادات العرض تتغيّر بين GetDisplayConfigBufferSizes و QueryDisplayConfig
// (توصيل/فصل شاشة) فبيرجّع ERROR_INSUFFICIENT_BUFFER — نعيد المحاولة كام مرة.
bool FetchPaths(UINT32 flags, std::vector<DISPLAYCONFIG_PATH_INFO>* out) {
  out->clear();
  std::vector<DISPLAYCONFIG_PATH_INFO> paths;
  std::vector<DISPLAYCONFIG_MODE_INFO> modes;
  UINT32 path_count = 0;
  UINT32 mode_count = 0;

  LONG rc = ERROR_INSUFFICIENT_BUFFER;
  for (int attempt = 0; attempt < 4 && rc == ERROR_INSUFFICIENT_BUFFER;
       ++attempt) {
    rc = ::GetDisplayConfigBufferSizes(flags, &path_count, &mode_count);
    if (rc != ERROR_SUCCESS) return false;
    if (path_count == 0) return true;  // مفيش مسارات (مثلاً الجلسة locked)
    paths.assign(path_count, DISPLAYCONFIG_PATH_INFO{});
    modes.assign(mode_count > 0 ? mode_count : 1, DISPLAYCONFIG_MODE_INFO{});
    // topologyId لازم يكون nullptr مع QDC_ONLY_ACTIVE_PATHS و QDC_ALL_PATHS.
    rc = ::QueryDisplayConfig(flags, &path_count, paths.data(), &mode_count,
                              modes.data(), nullptr);
  }
  if (rc != ERROR_SUCCESS) return false;
  if (path_count > paths.size()) return false;  // حماية
  paths.resize(path_count);
  out->swap(paths);
  return true;
}

// فيه شاشة داخلية متاحة (موصولة بالجهاز) ومفيش أي مسار نشط عليها؟
// (Second screen only / غطاء اللابتوب مقفول على دوك.)
bool InternalPanelPresentButInactive() {
  std::vector<DISPLAYCONFIG_PATH_INFO> all;
  if (!FetchPaths(QDC_ALL_PATHS, &all)) return false;  // مفيش حكم
  for (size_t i = 0; i < all.size(); ++i) {
    const DISPLAYCONFIG_PATH_INFO& p = all[i];
    if (!IsInternalPath(p) || !p.targetInfo.targetAvailable) continue;
    bool target_active = false;
    for (size_t j = 0; j < all.size(); ++j) {
      if ((all[j].flags & DISPLAYCONFIG_PATH_ACTIVE) != 0 &&
          SameTarget(p, all[j])) {
        target_active = true;
        break;
      }
    }
    if (!target_active) return true;
  }
  return false;
}

}  // namespace

DisplayStatus QueryDisplays() {
  DisplayStatus s;

  std::vector<DISPLAYCONFIG_PATH_INFO> paths;
  if (!FetchPaths(QDC_ONLY_ACTIVE_PATHS, &paths)) return s;  // ok=false

  int active = 0;
  bool cloned = false;
  bool sole_active_is_external = false;
  std::string types;
  for (size_t i = 0; i < paths.size(); ++i) {
    const DISPLAYCONFIG_PATH_INFO& p = paths[i];
    if ((p.flags & DISPLAYCONFIG_PATH_ACTIVE) == 0) continue;
    ++active;
    sole_active_is_external = !IsInternalPath(p);
    if (!types.empty()) types.push_back(',');
    types += TechName(static_cast<UINT32>(p.targetInfo.outputTechnology));
    for (size_t j = 0; j < i; ++j) {
      const DISPLAYCONFIG_PATH_INFO& q = paths[j];
      if ((q.flags & DISPLAYCONFIG_PATH_ACTIVE) != 0 && SameSource(p, q)) {
        cloned = true;
      }
    }
  }

  s.ok = true;
  s.active_paths = active;
  s.cloned = cloned;
  s.types = types;
  // Second screen only: مسار نشط واحد وهو خارجي، والشاشة الداخلية موجودة بس
  // مُطفأة. الاستعلام عن كل المسارات بيحصل في الحالة دي بس.
  if (active == 1 && sole_active_is_external) {
    s.internal_off = InternalPanelPresentButInactive();
  }
  return s;
}
