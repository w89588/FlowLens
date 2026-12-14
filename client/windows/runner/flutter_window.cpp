#include <winsock2.h>
#include <ws2tcpip.h>
#include "flutter_window.h"
#include "resident_tray.h"

#include <commdlg.h>
#include <shlobj.h>
#include <shobjidl.h>
#include <wrl/client.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include "utils.h"

#include <optional>

#include "flutter/generated_plugin_registrant.h"

namespace {
// Registry data identifies the installed desktop only. Never launch a core
// from a path supplied by the registry, a profile, or the working directory.
bool IsInstalledDesktop() {
  std::wstring app(32768, L'\0');
  const DWORD n = GetModuleFileNameW(nullptr, app.data(),
                                     static_cast<DWORD>(app.size()));
  if (n == 0 || n >= app.size()) return false;
  app.resize(n);
  std::wstring dir(32768, L'\0');
  DWORD bytes = static_cast<DWORD>(dir.size() * sizeof(wchar_t));
  if (RegGetValueW(HKEY_LOCAL_MACHINE, L"Software\\FlowLens", L"InstallDir",
                   RRF_RT_REG_SZ | RRF_SUBKEY_WOW6464KEY, nullptr,
                   dir.data(), &bytes) != ERROR_SUCCESS) return false;
  dir.resize(wcslen(dir.c_str()));
  dir += L"\\FlowLens.exe";
  return CompareStringOrdinal(app.c_str(), -1, dir.c_str(), -1, TRUE) == CSTR_EQUAL;
}
}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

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
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter::MethodChannel<flutter::EncodableValue> files(
      flutter_controller_->engine()->messenger(), "dev.flowlens/core",
      &flutter::StandardMethodCodec::GetInstance());
  files.SetMethodCallHandler(
      [this](const auto& call, auto result) {
        if (call.method_name() == "windowTheme") {
          const auto* dark = std::get_if<bool>(call.arguments());
          if (!dark) {
            result->Error("windowTheme", "Expected a boolean brightness flag");
            return;
          }
          SetWindowThemeDark(*dark);
          result->Success();
          return;
        }
        if (call.method_name() == "runtimeDirectory") {
          if (!IsInstalledDesktop()) {
            result->Success();
            return;
          }
          PWSTR base = nullptr;
          if (FAILED(SHGetKnownFolderPath(FOLDERID_ProgramFilesX64, 0,
                                          nullptr, &base))) {
            result->Error("runtime", "Cannot locate Program Files");
            return;
          }
          const auto path = std::wstring(base) + L"\\FlowLens Runtime";
          CoTaskMemFree(base);
          result->Success(flutter::EncodableValue(Utf8FromUtf16(path.c_str())));
          return;
        }
        if (call.method_name() == "residentInit") {
          if (!tray_) {
            tray_ = std::make_unique<ResidentTray>(
                GetHandle(), flutter_controller_->engine()->messenger());
          }
          const auto* hide = std::get_if<bool>(call.arguments());
          result->Success(flutter::EncodableValue(tray_->Configure(hide && *hide)));
          return;
        }
        if (call.method_name() == "quickShortcut" && tray_) {
          const auto* enabled = std::get_if<bool>(call.arguments());
          result->Success(flutter::EncodableValue(enabled && tray_->Shortcut(*enabled)));
          return;
        }
        if (call.method_name() == "residentShowMenu" && tray_) {
          result->Success(flutter::EncodableValue(tray_->ShowMenu(call.arguments())));
          return;
        }
        if (call.method_name() == "focusWindow") {
          ShowWindow(GetHandle(), SW_SHOW);
          if (IsIconic(GetHandle())) ShowWindow(GetHandle(), SW_RESTORE);
          SetForegroundWindow(GetHandle());
          result->Success();
          return;
        }
        if (call.method_name() == "closeWindow") {
          if (tray_) tray_->ApproveClose();
          PostMessageW(GetHandle(), WM_CLOSE, 0, 0);
          result->Success();
          return;
        }
        if (call.method_name() == "chooseDataDirectory") {
          Microsoft::WRL::ComPtr<IFileOpenDialog> picker;
          Microsoft::WRL::ComPtr<IShellItem> folder;
          FILEOPENDIALOGOPTIONS flags = 0;
          HRESULT hr = CoCreateInstance(CLSID_FileOpenDialog, nullptr,
                                        CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&picker));
          if (SUCCEEDED(hr)) hr = picker->GetOptions(&flags);
          if (SUCCEEDED(hr)) {
            hr = picker->SetOptions(flags | FOS_PICKFOLDERS | FOS_FORCEFILESYSTEM |
                                    FOS_PATHMUSTEXIST | FOS_NOCHANGEDIR |
                                    FOS_DONTADDTORECENT);
          }
          if (SUCCEEDED(hr)) hr = picker->Show(GetHandle());
          if (hr == HRESULT_FROM_WIN32(ERROR_CANCELLED)) {
            result->Success();
            return;
          }
          if (SUCCEEDED(hr)) hr = picker->GetResult(&folder);
          PWSTR path = nullptr;
          if (SUCCEEDED(hr)) hr = folder->GetDisplayName(SIGDN_FILESYSPATH, &path);
          if (FAILED(hr) || !path) {
            result->Error("directory", "Cannot select data directory");
          } else {
            result->Success(flutter::EncodableValue(Utf8FromUtf16(path)));
          }
          CoTaskMemFree(path);
          return;
        }
        const bool adb = call.method_name() == "openAdb";
        const bool hdc = call.method_name() == "openHdc";
        const bool pem = call.method_name() == "openPem";
        const bool backup = call.method_name() == "openBackup";
        const bool qr = call.method_name() == "openNodeQr";
        const bool profile = call.method_name() == "openProfile";
        if (!adb && !hdc && !pem && !backup && !qr && !profile && call.method_name() != "openArchive") {
          result->NotImplemented();
          return;
        }
        std::vector<wchar_t> buffer(32768);
        OPENFILENAMEW picker{};
        picker.lStructSize = sizeof(picker);
        picker.hwndOwner = GetHandle();
        picker.lpstrFilter = adb ? L"Android Debug Bridge (adb.exe)\0adb.exe\0\0"
            : hdc ? L"HarmonyOS Device Connector (hdc.exe)\0hdc.exe\0\0"
            : pem
            ? L"PEM files (*.crt;*.pem;*.key;*.cer)\0*.crt;*.pem;*.key;*.cer\0All files\0*.*\0\0"
            : profile ? L"Mihomo / Clash (*.yaml;*.yml;*.json)\0*.yaml;*.yml;*.json\0YAML (*.yaml;*.yml)\0*.yaml;*.yml\0JSON (*.json)\0*.json\0\0"
            : qr ? L"QR image (*.png;*.jpg;*.jpeg)\0*.png;*.jpg;*.jpeg\0\0"
            : backup ? L"FlowLens Backup (*.flowlens)\0*.flowlens;*.procs\0\0"
                     : L"HTTP Archive (*.har)\0*.har\0All files\0*.*\0\0";
        picker.lpstrFile = buffer.data();
        picker.nMaxFile = static_cast<DWORD>(buffer.size());
        picker.Flags = OFN_FILEMUSTEXIST | OFN_PATHMUSTEXIST | OFN_NOCHANGEDIR;
        if (adb || hdc || pem || backup || qr || profile) picker.Flags |= OFN_DONTADDTORECENT;
        if (GetOpenFileNameW(&picker)) {
          result->Success(flutter::EncodableValue(Utf8FromUtf16(buffer.data())));
        } else if (CommDlgExtendedError() != 0) {
          result->Error("open", "Cannot open file dialog");
        } else {
          result->Success();
        }
      });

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
  tray_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (tray_ && tray_->Handle(message, wparam, lparam)) return 0;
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
