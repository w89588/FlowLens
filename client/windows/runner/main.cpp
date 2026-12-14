#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "flutter_window.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  const auto args = GetCommandLineArguments();
  const bool capture = args.size() == 1 && args.front() == "--capture";
  if (capture && GetFileType(GetStdHandle(STD_INPUT_HANDLE)) != FILE_TYPE_PIPE) {
    return EXIT_FAILURE;
  }
  HANDLE singleton = CreateMutexW(nullptr, FALSE, capture
      ? L"Local\\FlowLens-Desktop-Capture-v1" : L"Local\\FlowLens-Desktop-UI-v1");
  // Keep mixed-version sessions mutually exclusive throughout the upgrade.
  HANDLE previous = nullptr;
  if (singleton && GetLastError() != ERROR_ALREADY_EXISTS) {
    previous = CreateMutexW(nullptr, FALSE, capture
        ? L"Local\\Procs-Desktop-Capture-v1" : L"Local\\Procs-Desktop-UI-v1");
  }
  const wchar_t* title = capture ? L"FlowLens - \u6293\u5305\u5de5\u4f5c\u53f0" : L"FlowLens";
  if (!previous || GetLastError() == ERROR_ALREADY_EXISTS) {
    HWND existing = FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", title);
    if (!existing) {
      // Both versions share a mutex while the existing session is running.
      existing = FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW",
                             capture ? L"Procs - \u6293\u5305\u5de5\u4f5c\u53f0" : L"Procs");
    }
    if (existing) {
      if (IsIconic(existing)) ShowWindow(existing, SW_RESTORE);
      ShowWindow(existing, SW_SHOW);
      SetForegroundWindow(existing);
    }
    if (previous) CloseHandle(previous);
    if (singleton) CloseHandle(singleton);
    return EXIT_SUCCESS;
  }
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!capture && !::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  if (capture) project.set_dart_entrypoint_arguments({"capture"});

  FlutterWindow window(project);
  Win32Window::Point origin(capture ? 56 : 10, capture ? 54 : 10);
  Win32Window::Size size(capture ? 1320 : 1380, capture ? 820 : 850);
  if (!window.Create(title, origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  CloseHandle(previous);
  CloseHandle(singleton);
  return EXIT_SUCCESS;
}
