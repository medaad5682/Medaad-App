#ifndef RUNNER_APP_SECRET_CHANNEL_H_
#define RUNNER_APP_SECRET_CHANNEL_H_

#include <flutter/flutter_engine.h>

// يسجّل MethodChannel باسم "medaad/windows_security" يرد على طلب
// "getAppSecret" بفك تعمية x-app-secret. القيمة المُعمّاة ومفتاح الفك موجودان
// هنا بس (native)، مش في كود Dart خالص.
void RegisterAppSecretChannel(flutter::FlutterEngine* engine);

#endif  // RUNNER_APP_SECRET_CHANNEL_H_
