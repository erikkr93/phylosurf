#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter_windows.h>
#include <windows.h>

#include <algorithm>
#include <cwctype>
#include <string>

#include "flutter_window.h"
#include "utils.h"

namespace {

constexpr int kDefaultWindowWidth = 1280;
constexpr int kDefaultWindowHeight = 720;
constexpr int kMinWindowWidth = 760;
constexpr int kMinWindowHeight = 520;

struct InitialWindowBounds {
  Win32Window::Point origin;
  Win32Window::Size size;
};

InitialWindowBounds ComputeInitialWindowBounds() {
  RECT work_area{};
  if (!::SystemParametersInfoW(SPI_GETWORKAREA, 0, &work_area, 0)) {
    return {
        Win32Window::Point(10, 10),
        Win32Window::Size(static_cast<unsigned int>(kDefaultWindowWidth),
                          static_cast<unsigned int>(kDefaultWindowHeight)),
    };
  }

  const HMONITOR primary_monitor =
      ::MonitorFromPoint(POINT{0, 0}, MONITOR_DEFAULTTOPRIMARY);
  const UINT dpi = FlutterDesktopGetDpiForMonitor(primary_monitor);
  const double scale_factor =
      dpi > 0 ? (static_cast<double>(dpi) / 96.0) : 1.0;

  const int work_left = static_cast<int>(work_area.left / scale_factor);
  const int work_top = static_cast<int>(work_area.top / scale_factor);
  const int work_width =
      static_cast<int>((work_area.right - work_area.left) / scale_factor);
  const int work_height =
      static_cast<int>((work_area.bottom - work_area.top) / scale_factor);

  const int max_width =
      std::max(kMinWindowWidth, static_cast<int>(work_width * 0.92));
  const int max_height =
      std::max(kMinWindowHeight, static_cast<int>(work_height * 0.92));

  const int width = std::clamp(kDefaultWindowWidth, kMinWindowWidth, max_width);
  const int height =
      std::clamp(kDefaultWindowHeight, kMinWindowHeight, max_height);

  const int origin_x =
      std::max(0, work_left + std::max(0, (work_width - width) / 2));
  const int origin_y =
      std::max(0, work_top + std::max(0, (work_height - height) / 2));

  return {
      Win32Window::Point(static_cast<unsigned int>(origin_x),
                         static_cast<unsigned int>(origin_y)),
      Win32Window::Size(static_cast<unsigned int>(width),
                        static_cast<unsigned int>(height)),
  };
}

std::wstring ResolveWindowTitle() {
#ifdef _DEBUG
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
#endif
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
  const InitialWindowBounds bounds = ComputeInitialWindowBounds();
  if (!window.Create(ResolveWindowTitle(), bounds.origin, bounds.size)) {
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
