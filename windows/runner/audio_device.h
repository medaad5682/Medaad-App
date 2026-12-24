#ifndef RUNNER_AUDIO_DEVICE_H_
#define RUNNER_AUDIO_DEVICE_H_

#include <string>

// اسم (UTF-8) جهاز إخراج الصوت الافتراضي، أو "" لو اتعذّر.
// لازم COM يكون متهيّأ على الخيط (main.cpp بيعمل CoInitializeEx).
std::string DefaultAudioOutputName();

#endif  // RUNNER_AUDIO_DEVICE_H_
