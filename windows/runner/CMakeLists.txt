cmake_minimum_required(VERSION 3.14)
project(runner LANGUAGES CXX)

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.
add_executable(${BINARY_NAME} WIN32
  "app_secret_channel.cpp"
  "audio_device.cpp"
  "device_id_store.cpp"
  "integrity_check.cpp"
  "native_checks.cpp"
  "process_hardening.cpp"
  "remote_control_check.cpp"
  "structural_checks.cpp"
  "flutter_window.cpp"
  "main.cpp"
  "utils.cpp"
  "win32_window.cpp"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
  "Runner.rc"
  "runner.exe.manifest"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})

# Add preprocessor definitions for the build version.
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION=\"${FLUTTER_VERSION}\"")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MAJOR=${FLUTTER_VERSION_MAJOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MINOR=${FLUTTER_VERSION_MINOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_PATCH=${FLUTTER_VERSION_PATCH}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_BUILD=${FLUTTER_VERSION_BUILD}")

# Disable Windows macros that collide with C++ standard library functions.
target_compile_definitions(${BINARY_NAME} PRIVATE "NOMINMAX")

# 🪟 x-app-secret المُعمّاة (hex): تجي من متغير البيئة APP_SECRET وقت البناء
# (GitHub Secret WINDOWS_APP_SECRET)، وتتضمّن مباشرة في الملف التنفيذي —
# فك التعمية في app_secret_channel.cpp. لو المتغير مش موجود (مثلاً تشغيل
# محلي عادي بـ flutter run)، تفضل فاضية بأمان (راجع الـ #ifndef هناك).
if(DEFINED ENV{APP_SECRET})
  target_compile_definitions(${BINARY_NAME} PRIVATE "APP_SECRET_OBFUSCATED_HEX=\"$ENV{APP_SECRET}\"")
endif()

# 🔒 [الجزء 1] مفتاح XOR عشوائي لكل بناء (بيولّده الـ workflow). لو مش موجود
# (بناء محلي) بيستخدم الكود المفتاح الثابت القديم تلقائيًا.
if(DEFINED ENV{APP_SECRET_KEY})
  target_compile_definitions(${BINARY_NAME} PRIVATE "APP_SECRET_XOR_KEY_HEX=\"$ENV{APP_SECRET_KEY}\"")
endif()

# 🔒 [المرحلة 1 - بند 1] المفتاح العام لفحص سلامة الملفات (X||Y بـ hex) +
# وضع التطبيق (1 = قفل عند الفشل، غير كده = تقارير فقط). بيجوا من الـ workflow.
# لو مش موجودين (بناء محلي) الفحص بيتخطّى نفسه (not_configured).
if(DEFINED ENV{INTEGRITY_PUBKEY_HEX})
  target_compile_definitions(${BINARY_NAME} PRIVATE "INTEGRITY_PUBKEY_HEX=\"$ENV{INTEGRITY_PUBKEY_HEX}\"")
endif()
if("$ENV{INTEGRITY_ENFORCE}" STREQUAL "1")
  target_compile_definitions(${BINARY_NAME} PRIVATE "INTEGRITY_ENFORCE=1")
elseif("$ENV{INTEGRITY_ENFORCE}" STREQUAL "0")
  target_compile_definitions(${BINARY_NAME} PRIVATE "INTEGRITY_ENFORCE=0")
endif()

# 🔒 [المرحلة 2 - بند 8] مفاتيح تحصين العملية (راجع process_hardening.h). كل واحد
# بيجي من متغير بيئة من الـ workflow (GitHub Variables): "1" = شغّله، "0" = اقفله،
# أي حاجة تانية = الافتراضي المكتوب في الـ header.
foreach(flag HARDEN_DLL_DIRS HARDEN_IMAGE_LOAD HARDEN_EXTENSION_POINTS HARDEN_PROCESS_DACL HARDEN_DYNAMIC_CODE)
  if("$ENV{${flag}}" STREQUAL "1")
    target_compile_definitions(${BINARY_NAME} PRIVATE "${flag}=1")
  elseif("$ENV{${flag}}" STREQUAL "0")
    target_compile_definitions(${BINARY_NAME} PRIVATE "${flag}=0")
  endif()
endforeach()

# 🔒 [الفحوصات البنيوية] معرّف البناء (مثلًا GITHUB_SHA) بيتكتب في startup.log، و
# DETECTION_SELFTEST=1 (بناء تجريبي بس!) بيشغّل positive control: thread في ذاكرة
# private + منطقة MEM_MAPPED تنفيذية بـ PE وهمي، وبيسجّل PASS/FAIL. أي قيمة تانية = 0.
if(DEFINED ENV{BUILD_ID})
  target_compile_definitions(${BINARY_NAME} PRIVATE "BUILD_ID=\"$ENV{BUILD_ID}\"")
endif()
if("$ENV{DETECTION_SELFTEST}" STREQUAL "1")
  target_compile_definitions(${BINARY_NAME} PRIVATE "DETECTION_SELFTEST=1")
endif()

# Add dependency libraries and include directories. Add any application-specific
# dependencies here.
target_link_libraries(${BINARY_NAME} PRIVATE flutter flutter_wrapper_app)
target_link_libraries(${BINARY_NAME} PRIVATE "dwmapi.lib")
target_link_libraries(${BINARY_NAME} PRIVATE "bcrypt.lib")
target_link_libraries(${BINARY_NAME} PRIVATE "advapi32.lib")
# 🔒 CryptProtectMemory (تشفير معرّف الجهاز في الذاكرة — device_id_store.cpp)
target_link_libraries(${BINARY_NAME} PRIVATE "crypt32.lib")
# 🔒 [المرحلة 2 - ١] WinVerifyTrust (فحص توقيع الموديولات في native_checks.cpp)
target_link_libraries(${BINARY_NAME} PRIVATE "wintrust.lib")
# 🔒 GetFileVersionInfo/VerQueryValue (اسم شركة صاحب الـ hook — native_checks.cpp)
target_link_libraries(${BINARY_NAME} PRIVATE "version.lib")
# 🔒 WTSQuerySessionInformation (بروتوكول الجلسة: RDP/ICA — remote_control_check.cpp)
target_link_libraries(${BINARY_NAME} PRIVATE "wtsapi32.lib")
target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")

# Run the Flutter tool portions of the build. This must not be removed.
add_dependencies(${BINARY_NAME} flutter_assemble)
