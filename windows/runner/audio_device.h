#ifndef RUNNER_AUDIO_DEVICE_H_
#define RUNNER_AUDIO_DEVICE_H_

#include <string>

// اسم (UTF-8) جهاز إخراج الصوت الافتراضي، أو "" لو اتعذّر.
// لازم COM يكون متهيّأ على الخيط (main.cpp بيعمل CoInitializeEx).
std::string DefaultAudioOutputName();

// الـ Default Format الحقيقي لجهاز الإخراج الافتراضي، زي ما هو ظاهر في
// Sound > Properties > Advanced (الصيغة اللي محرّك ويندوز بيشغّل بيها الجهاز،
// وهي اللي الوضع الحصري بيقبلها دايمًا).
struct AudioDeviceFormat {
  bool valid = false;        // false = القراءة فشلت (المتصل لازم يرجع للتخمين).
  int channels = 0;          // nChannels
  int sample_rate = 0;       // nSamplesPerSec
  int bits = 0;              // wBitsPerSample (حجم الحاوية)
  int valid_bits = 0;        // wValidBitsPerSample (لو EXTENSIBLE، غير كده = bits)
  bool is_float = false;     // IEEE float بدل PCM صحيح
  unsigned long channel_mask = 0;  // dwChannelMask (0 = غير معروف)
};

// بتقرأ PKEY_AudioEngine_DeviceFormat للجهاز الافتراضي. مبترميش استثناءات،
// ولو أي خطوة فشلت بترجّع valid=false.
AudioDeviceFormat DefaultAudioDeviceFormat();

#endif  // RUNNER_AUDIO_DEVICE_H_
