#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <algorithm>
#include <cwctype>
#include <string>

#include "flutter_window.h"
#include "utils.h"

namespace {

std::wstring ResolveWindowTitle() {
  wchar_t exe_path[MAX_PATH] = {};
  const DWORD path_len = ::GetModuleFileNameW(nullptr, exe_path, MAX_PATH);
  if (path_len > 0 && path_len < MAX_PATH) {
    std::wstring exe_name(exe_path, path_len);
    const size_t slash = exe_name.find_last_of(L"\\/");
    if (slash != std::wstring::npos) {
      exe_name = exe_name.substr(slash + 1);
    }
    std::transform(
        exe_name.begin(), exe_name.end(), exe_name.begin(), [](wchar_t c) {
          return static_cast<wchar_t>(std::towlower(static_cast<wint_t>(c)));
        });
    if (exe_name == L"phylosurf_tts_lab.exe") {
      return L"PhyloSurf TTS Validation Lab";
    }
  }
  return L"PhyloSurf";
}

}  // namespace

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

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(ResolveWindowTitle(), origin, size)) {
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
