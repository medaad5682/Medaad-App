#include "audio_device.h"

#include <windows.h>
// initguid.h لازم قبل الهيدرات دي عشان PKEY_Device_FriendlyName يتعرّف هنا.
#include <initguid.h>
#include <mmdeviceapi.h>
#include <functiondiscoverykeys_devpkey.h>

std::string DefaultAudioOutputName() {
  std::string name;
  IMMDeviceEnumerator* enumerator = nullptr;
  IMMDevice* device = nullptr;
  IPropertyStore* store = nullptr;
  if (SUCCEEDED(::CoCreateInstance(
          __uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL,
          __uuidof(IMMDeviceEnumerator),
          reinterpret_cast<void**>(&enumerator))) &&
      SUCCEEDED(enumerator->GetDefaultAudioEndpoint(eRender, eMultimedia,
                                                    &device)) &&
      SUCCEEDED(device->OpenPropertyStore(STGM_READ, &store))) {
    PROPVARIANT value;
    PropVariantInit(&value);
    if (SUCCEEDED(store->GetValue(PKEY_Device_FriendlyName, &value)) &&
        value.vt == VT_LPWSTR && value.pwszVal) {
      const int n = ::WideCharToMultiByte(CP_UTF8, 0, value.pwszVal, -1,
                                          nullptr, 0, nullptr, nullptr);
      if (n > 1) {
        name.resize(static_cast<size_t>(n));
        ::WideCharToMultiByte(CP_UTF8, 0, value.pwszVal, -1, &name[0], n,
                              nullptr, nullptr);
        name.resize(static_cast<size_t>(n - 1));
      }
    }
    PropVariantClear(&value);
  }
  if (store) store->Release();
  if (device) device->Release();
  if (enumerator) enumerator->Release();
  return name;
}
