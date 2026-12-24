#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <algorithm>
#include <string>
#include <vector>

#include "desk.h"
#include "flutter_window.h"
#include "utils.h"

namespace {

constexpr wchar_t kTitle[] = L"Ember";

// Whether this is the only Ember. Two at once would write to the same database
// and fight over the sync port, so a second one brings the first forward and
// stops. When there is no window yet, the first is either starting or closing:
// wait for it, as Ember may just have been closed to start again.
//
// Started out of sight, it leaves the first as it is. With --quit it closes the
// first and waits until that is done, so an update can replace the files.
// |command| is what the first one does when it comes forward.
bool IsOnlyEmber(HANDLE mutex, bool hidden, bool quit, WPARAM command) {
  if (!mutex) {
    return true;
  }
  for (int i = 0; i < 100; i++) {
    const DWORD got = ::WaitForSingleObject(mutex, i == 0 ? 0 : 100);
    if (got == WAIT_OBJECT_0 || got == WAIT_ABANDONED) {
      return true;
    }
    if (HWND first = ::FindWindow(Win32Window::kClassName, kTitle)) {
      if (quit) {
        ::PostMessage(first, desk::CommandMessage(), desk::kQuit, 0);
        ::WaitForSingleObject(mutex, 15000);
      } else if (!hidden) {
        // Only the program that was just started may let another come forward.
        DWORD process = 0;
        ::GetWindowThreadProcessId(first, &process);
        ::AllowSetForegroundWindow(process);
        ::PostMessage(first, desk::CommandMessage(), command, 0);
      }
      return false;
    }
  }
  return false;
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();
  const auto has = [&](const char* flag) {
    return std::find(command_line_arguments.begin(),
                     command_line_arguments.end(),
                     flag) != command_line_arguments.end();
  };
  const bool hidden = has("--hidden");
  const bool quit = has("--quit");
  // From the menu of the taskbar button.
  WPARAM command = desk::kShow;
  for (const std::string& argument : command_line_arguments) {
    if (desk::CommandOf(argument) != desk::kShow) {
      command = desk::CommandOf(argument);
    }
  }

  // Held until this process ends.
  HANDLE mutex = ::CreateMutex(nullptr, FALSE, L"Local\\app.hub.personal.Ember");
  if (!IsOnlyEmber(mutex, hidden, quit, command) || quit) {
    return EXIT_SUCCESS;
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project, hidden, desk::ActionOf(command));
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1200, 820);
  if (!window.Create(kTitle, origin, size)) {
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
