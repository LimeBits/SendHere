#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <cwchar>

#include "flutter_window.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  // Flutter 3.47+ enables Impeller by default on Windows. While chasing a
  // Windows 10 report where the composer showed no typed text we pinned the
  // Skia renderer here; the real cause turned out to be a Dart-side focus bug,
  // but Skia is kept as the conservative default for the Windows build. Set
  // SENDHERE_IMPELLER=1 in the environment to opt back into Impeller.
  wchar_t impeller_env[8] = {0};
  const DWORD impeller_len =
      ::GetEnvironmentVariableW(L"SENDHERE_IMPELLER", impeller_env, 8);
  const bool use_impeller = impeller_len > 0 && impeller_len < 8 &&
                            std::wcscmp(impeller_env, L"1") == 0;
  project.set_impeller_switch(use_impeller
                                  ? flutter::ImpellerSwitch::Enabled
                                  : flutter::ImpellerSwitch::Disabled);

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"SendHere", origin, size)) {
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
