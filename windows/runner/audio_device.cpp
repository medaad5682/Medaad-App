#include "audio_device.h"

#include <windows.h>
// initguid.h لازم قبل الهيدرات دي عشان PKEY_Device_FriendlyName يتعرّف هنا.
#include <initguid.h>
#include <mmdeviceapi.h>
#include <functiondiscoverykeys_devpkey.h>
#include <mmreg.h>
// ks.h لازم قبل ksmedia.h (Windows SDK 10.0.26100 بيرمي C1189 لو الترتيب غلط).
#include <ks.h>
#include <ksmedia.h>  // KSDATAFORMAT_SUBTYPE_PCM / IEEE_FLOAT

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

namespace {

// PKEY_AudioEngine_DeviceFormat = {f19f064d-082c-4e27-bc73-6882a1bb8e4c}, 0
// معرّفة محليًا (نفس القيمة بالظبط) عشان مانعتمدش على إن نسخة الـ SDK تعرّفها
// في أي هيدر، ومانتعارضش مع initguid.h فوق.
const PROPERTYKEY kPkeyAudioEngineDeviceFormat = {
    {0xf19f064d, 0x082c, 0x4e27,
     {0xbc, 0x73, 0x68, 0x82, 0xa1, 0xbb, 0x8e, 0x4c}},
    0};

}  // namespace

AudioDeviceFormat DefaultAudioDeviceFormat() {
  AudioDeviceFormat out;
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
    // القيمة VT_BLOB جواها WAVEFORMATEX (أو WAVEFORMATEXTENSIBLE).
    if (SUCCEEDED(store->GetValue(kPkeyAudioEngineDeviceFormat, &value)) &&
        value.vt == VT_BLOB && value.blob.pBlobData &&
        value.blob.cbSize >= sizeof(WAVEFORMATEX)) {
      const WAVEFORMATEX* wf =
          reinterpret_cast<const WAVEFORMATEX*>(value.blob.pBlobData);
      out.channels = wf->nChannels;
      out.sample_rate = static_cast<int>(wf->nSamplesPerSec);
      out.bits = wf->wBitsPerSample;
      out.valid_bits = wf->wBitsPerSample;
      bool known = false;
      if (wf->wFormatTag == WAVE_FORMAT_PCM) {
        known = true;
      } else if (wf->wFormatTag == WAVE_FORMAT_IEEE_FLOAT) {
        out.is_float = true;
        known = true;
      } else if (wf->wFormatTag == WAVE_FORMAT_EXTENSIBLE &&
                 wf->cbSize >= 22 &&
                 value.blob.cbSize >= sizeof(WAVEFORMATEXTENSIBLE)) {
        const WAVEFORMATEXTENSIBLE* wfx =
            reinterpret_cast<const WAVEFORMATEXTENSIBLE*>(wf);
        if (wfx->Samples.wValidBitsPerSample > 0 &&
            wfx->Samples.wValidBitsPerSample <= wf->wBitsPerSample) {
          out.valid_bits = wfx->Samples.wValidBitsPerSample;
        }
        out.channel_mask = wfx->dwChannelMask;
        if (IsEqualGUID(wfx->SubFormat, KSDATAFORMAT_SUBTYPE_PCM)) {
          known = true;
        } else if (IsEqualGUID(wfx->SubFormat,
                               KSDATAFORMAT_SUBTYPE_IEEE_FLOAT)) {
          out.is_float = true;
          known = true;
        }
      }
      // قيم مستحيلة/غير مفهومة = نعتبر القراءة فاشلة (المتصل بيرجع للتخمين).
      out.valid = known && out.channels >= 1 && out.channels <= 16 &&
                  out.sample_rate >= 8000 && out.sample_rate <= 768000 &&
                  out.bits >= 8 && out.bits <= 64;
    }
    PropVariantClear(&value);
  }
  if (store) store->Release();
  if (device) device->Release();
  if (enumerator) enumerator->Release();
  if (!out.valid) out = AudioDeviceFormat();
  return out;
}
