#include "flutter_window.h"

#include <flutter/standard_method_codec.h>
#include <shellapi.h>
#include <shobjidl.h>
#include <shlobj.h>

#include <algorithm>
#include <optional>
#include <string>

#include "flutter/generated_plugin_registrant.h"
#include "utils.h"

namespace {

std::wstring Utf16FromUtf8(const std::string& utf8) {
  if (utf8.empty()) {
    return std::wstring();
  }
  const int required = ::MultiByteToWideChar(
      CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), nullptr, 0);
  if (required <= 0) {
    return std::wstring();
  }
  std::wstring wide(static_cast<size_t>(required), L'\0');
  const int converted = ::MultiByteToWideChar(
      CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), wide.data(),
      required);
  if (converted <= 0) {
    return std::wstring();
  }
  return wide;
}

std::optional<std::string> ShowNativeSaveFileDialog(
    HWND owner,
    const std::string& suggested_name,
    const std::string& title,
    const wchar_t* filter_label,
    const wchar_t* filter_pattern,
    const wchar_t* default_ext) {
  IFileSaveDialog* dialog = nullptr;
  HRESULT hr = ::CoCreateInstance(CLSID_FileSaveDialog, nullptr,
                                  CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&dialog));
  if (FAILED(hr) || dialog == nullptr) {
    return std::nullopt;
  }

  std::optional<std::string> selected_path;
  DWORD options = 0;
  if (SUCCEEDED(dialog->GetOptions(&options))) {
    dialog->SetOptions(options | FOS_OVERWRITEPROMPT | FOS_PATHMUSTEXIST |
                       FOS_FORCEFILESYSTEM);
  }

  const COMDLG_FILTERSPEC filters[] = {
      {filter_label, filter_pattern},
      {L"All Files (*.*)", L"*.*"},
  };
  dialog->SetFileTypes(ARRAYSIZE(filters), filters);
  dialog->SetFileTypeIndex(1);
  dialog->SetDefaultExtension(default_ext);

  if (!title.empty()) {
    const std::wstring wide_title = Utf16FromUtf8(title);
    if (!wide_title.empty()) {
      dialog->SetTitle(wide_title.c_str());
    }
  }

  if (!suggested_name.empty()) {
    const std::wstring wide_name = Utf16FromUtf8(suggested_name);
    if (!wide_name.empty()) {
      dialog->SetFileName(wide_name.c_str());
    }
  }

  hr = dialog->Show(owner);
  if (SUCCEEDED(hr)) {
    IShellItem* item = nullptr;
    if (SUCCEEDED(dialog->GetResult(&item)) && item != nullptr) {
      PWSTR file_path = nullptr;
      if (SUCCEEDED(item->GetDisplayName(SIGDN_FILESYSPATH, &file_path)) &&
          file_path != nullptr) {
        selected_path = Utf8FromUtf16(file_path);
        ::CoTaskMemFree(file_path);
      }
      item->Release();
    }
  }

  dialog->Release();
  return selected_path;
}

bool OpenFileWithDefaultApp(HWND owner, const std::string& path) {
  const std::wstring wide_path = Utf16FromUtf8(path);
  if (wide_path.empty()) {
    return false;
  }
  const HINSTANCE result = ::ShellExecuteW(
      owner, L"open", wide_path.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
  return reinterpret_cast<INT_PTR>(result) > 32;
}

bool RevealFileInExplorer(HWND owner, const std::string& path) {
  std::wstring wide_path = Utf16FromUtf8(path);
  if (wide_path.empty()) {
    return false;
  }
  std::replace(wide_path.begin(), wide_path.end(), L'/', L'\\');
  PIDLIST_ABSOLUTE pidl = ::ILCreateFromPathW(wide_path.c_str());
  if (pidl != nullptr) {
    const HRESULT hr = ::SHOpenFolderAndSelectItems(pidl, 0, nullptr, 0);
    ::ILFree(pidl);
    if (SUCCEEDED(hr)) {
      return true;
    }
  }
  const std::wstring params = L"/select,\"" + wide_path + L"\"";
  const HINSTANCE result = ::ShellExecuteW(
      owner, L"open", L"explorer.exe", params.c_str(), nullptr, SW_SHOWNORMAL);
  return reinterpret_cast<INT_PTR>(result) > 32;
}

std::string ExtractStringArg(const flutter::EncodableMap* args,
                             const char* key) {
  if (args == nullptr) {
    return std::string();
  }
  const auto it = args->find(flutter::EncodableValue(key));
  if (it == args->end()) {
    return std::string();
  }
  if (const auto* val = std::get_if<std::string>(&it->second)) {
    return *val;
  }
  return std::string();
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

void FlutterWindow::SetupPlatformChannel() {
  platform_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "phylosurf/windows_platform",
          &flutter::StandardMethodCodec::GetInstance());

  platform_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const auto* args =
            std::get_if<flutter::EncodableMap>(call.arguments());

        if (call.method_name() == "savePdfFile") {
          const std::string suggested_name =
              ExtractStringArg(args, "suggestedName");
          const std::string title = ExtractStringArg(args, "title");
          const auto chosen = ShowNativeSaveFileDialog(
              GetHandle(), suggested_name, title,
              L"PDF Document (*.pdf)", L"*.pdf", L"pdf");
          if (chosen.has_value() && !chosen->empty()) {
            result->Success(flutter::EncodableValue(*chosen));
          } else {
            result->Success();
          }
          return;
        }

        if (call.method_name() == "saveSvgFile") {
          const std::string suggested_name =
              ExtractStringArg(args, "suggestedName");
          const std::string title = ExtractStringArg(args, "title");
          const auto chosen = ShowNativeSaveFileDialog(
              GetHandle(), suggested_name, title,
              L"SVG Vector Graphic (*.svg)", L"*.svg", L"svg");
          if (chosen.has_value() && !chosen->empty()) {
            result->Success(flutter::EncodableValue(*chosen));
          } else {
            result->Success();
          }
          return;
        }

        if (call.method_name() == "openFile") {
          const std::string path = ExtractStringArg(args, "path");
          result->Success(flutter::EncodableValue(
              OpenFileWithDefaultApp(GetHandle(), path)));
          return;
        }

        if (call.method_name() == "revealInExplorer") {
          const std::string path = ExtractStringArg(args, "path");
          result->Success(flutter::EncodableValue(
              RevealFileInExplorer(GetHandle(), path)));
          return;
        }

        result->NotImplemented();
      });
}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetupPlatformChannel();
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  platform_channel_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
