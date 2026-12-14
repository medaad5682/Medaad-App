#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <cstdio>
#include <cstdlib>
#include <string>

#include "flutter_window.h"
#include "utils.h"

namespace {

std::wstring LogPath() {
  wchar_t* appdata = nullptr;
  size_t len = 0;
  _wdupenv_s(&appdata, &len, L"LOCALAPPDATA");
  std::wstring dir = (appdata && len > 0) ? appdata : L".";
  if (appdata) free(appdata);
  dir += L"\\Medaad";
  ::CreateDirectoryW(dir.c_str(), nullptr);
  return dir + L"\\startup.log";
}

void Log(const char* msg) {
  std::wstring path = LogPath();
  FILE* f = nullptr;
  if (_wfopen_s(&f, path.c_str(), L"a, ccs=UTF-8") != 0 || f == nullptr) return;
  SYSTEMTIME st;
  ::GetLocalTime(&st);
  fwprintf(f, L"%04d-%02d-%02d %02d:%02d:%02d.%03d  [native] %hs\n", st.wYear,
           st.wMonth, st.wDay, st.wHour, st.wMinute, st.wSecond,
           st.wMilliseconds, msg);
  fclose(f);
}

LONG WINAPI CrashHandler(EXCEPTION_POINTERS* info) {
  char buf[256];
  sprintf_s(buf, "UNHANDLED EXCEPTION code=0x%08lX address=%p",
            info->ExceptionRecord->ExceptionCode,
            info->ExceptionRecord->ExceptionAddress);
  Log(buf);
  return EXCEPTION_EXECUTE_HANDLER;
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  ::SetUnhandledExceptionFilter(CrashHandler);
  Log("=== startup begin ===");

  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }
  Log("console attach step done");

  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  Log("CoInitializeEx done");

  flutter::DartProject project(L"data");
  Log("DartProject created");

  std::vector<std::string> command_line_arguments = GetCommandLineArguments();
  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));
  Log("dart entrypoint args set");

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"Medaad", origin, size)) {
    Log("window.Create FAILED");
    return EXIT_FAILURE;
  }
  Log("window.Create ok");
  window.SetQuitOnClose(true);

  Log("entering message loop");
  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }
  Log("message loop exited");

  ::CoUninitialize();
  Log("=== exit ===");
  return EXIT_SUCCESS;
}
