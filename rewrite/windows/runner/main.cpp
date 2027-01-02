#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <shobjidl.h>
#include <windows.h>
#include <string>

#include "flutter_window.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Explicit AppUserModelID before any window/shell call: the Jump
  // List (platform_bridge.cpp) and the installer shortcuts must
  // agree on this ID or the taskbar tasks never attach. Failure is
  // silent; the app runs the same without a jump list.
  ::SetCurrentProcessExplicitAppUserModelID(L"lhjyxy99.GitApps");

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Single instance: a second launch (e.g. gitapps:// protocol)
  // brings the existing window forward instead of double-writing
  // the same data files.
  HANDLE mutex = ::CreateMutexW(nullptr, TRUE, L"GitAppsSingleInstance");
  if (mutex && ::GetLastError() == ERROR_ALREADY_EXISTS) {
    HWND existing = ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", L"GitApps");
    if (existing) {
      // Forward protocol/deep-link argument to the running instance.
      if (command_line && command_line[0] != L'\0') {
        std::wstring arg = command_line;
        if (arg.size() >= 2 && arg.front() == L'"' && arg.back() == L'"') {
          arg = arg.substr(1, arg.size() - 2);
        }
        int n = ::WideCharToMultiByte(CP_UTF8, 0, arg.data(),
                                      static_cast<int>(arg.size()), nullptr,
                                      0, nullptr, nullptr);
        std::string utf8(static_cast<size_t>(n), '\0');
        ::WideCharToMultiByte(CP_UTF8, 0, arg.data(),
                              static_cast<int>(arg.size()), utf8.data(), n,
                              nullptr, nullptr);
        COPYDATASTRUCT data{};
        data.dwData = 1;
        data.cbData = static_cast<DWORD>(utf8.size());
        data.lpData = utf8.data();
        ::SendMessageW(existing, WM_COPYDATA, 0,
                       reinterpret_cast<LPARAM>(&data));
      }
      ::ShowWindow(existing, SW_RESTORE);
      ::SetForegroundWindow(existing);
    }
    return EXIT_SUCCESS;
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"GitApps", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
