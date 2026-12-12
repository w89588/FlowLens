#include "flutter_window.h"

#include <commdlg.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include "utils.h"

#include <optional>

#include "flutter/generated_plugin_registrant.h"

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
      flutter_controller_->engine()->messenger(), "dev.procs/core",
      &flutter::StandardMethodCodec::GetInstance());
  files.SetMethodCallHandler(
      [this](const auto& call, auto result) {
        if (call.method_name() == "focusWindow") {
          if (IsIconic(GetHandle())) ShowWindow(GetHandle(), SW_RESTORE);
          SetForegroundWindow(GetHandle());
          result->Success();
          return;
        }
        if (call.method_name() == "closeWindow") {
          PostMessageW(GetHandle(), WM_CLOSE, 0, 0);
          result->Success();
          return;
        }
        const bool pem = call.method_name() == "openPem";
        if (!pem && call.method_name() != "openArchive") {
          result->NotImplemented();
          return;
        }
        std::vector<wchar_t> buffer(32768);
        OPENFILENAMEW picker{};
        picker.lStructSize = sizeof(picker);
        picker.hwndOwner = GetHandle();
        picker.lpstrFilter = pem
            ? L"PEM files (*.crt;*.pem;*.key;*.cer)\0*.crt;*.pem;*.key;*.cer\0All files\0*.*\0\0"
            : L"HTTP Archive (*.har)\0*.har\0All files\0*.*\0\0";
        picker.lpstrFile = buffer.data();
        picker.nMaxFile = static_cast<DWORD>(buffer.size());
        picker.Flags = OFN_FILEMUSTEXIST | OFN_PATHMUSTEXIST | OFN_NOCHANGEDIR;
        if (pem) picker.Flags |= OFN_DONTADDTORECENT;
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
