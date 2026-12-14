#ifndef RUNNER_RESIDENT_TRAY_H_
#define RUNNER_RESIDENT_TRAY_H_

#include <iphlpapi.h>
#include <shellapi.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <string>
#include <vector>
#include "resource.h"

// Only the main Flutter isolate creates this handle. The native tray holds no
// controller credentials; it returns opaque command IDs to the Dart window.
class ResidentTray {
 public:
  ResidentTray(HWND hwnd, flutter::BinaryMessenger* messenger)
      : channel_(messenger, "dev.flowlens/core",
                 &flutter::StandardMethodCodec::GetInstance()) {
    icon_.cbSize = sizeof(icon_);
    icon_.hWnd = hwnd;
    icon_.uID = 1;
    icon_.uCallbackMessage = kTray;
    icon_.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
    icon_.hIcon = LoadIconW(GetModuleHandleW(nullptr),
                            MAKEINTRESOURCEW(IDI_APP_ICON));
    wcscpy_s(icon_.szTip, L"FlowLens");
    taskbar_created_ = RegisterWindowMessageW(L"TaskbarCreated");
    Add();
    NotifyUnicastIpAddressChange(AF_UNSPEC, AddressChanged, hwnd, FALSE,
                                 &notification_);
  }

  ~ResidentTray() {
    Shortcut(false);
    if (notification_) CancelMibChangeNotify2(notification_);
    if (installed_) Shell_NotifyIconW(NIM_DELETE, &icon_);
  }

  bool Configure(bool hide) {
    if (!installed_) Add();
    hide_ = hide;
    return installed_;
  }

  bool Shortcut(bool enabled) {
    if (shortcut_ == enabled) return true;
    if (enabled) {
      if (!RegisterHotKey(icon_.hWnd, kShortcut, MOD_CONTROL | MOD_ALT | MOD_NOREPEAT, 'K')) return false;
    } else if (!UnregisterHotKey(icon_.hWnd, kShortcut)) {
      return false;
    }
    shortcut_ = enabled;
    return true;
  }

  void ApproveClose() { closing_ = true; }

  bool Handle(UINT msg, WPARAM wp, LPARAM lp) {
    if (closing_) return false;
    if (msg == WM_HOTKEY && wp == kShortcut && shortcut_) {
      Focus();
      channel_.InvokeMethod("quickShortcut", nullptr);
      return true;
    }
    if (msg == WM_CLOSE) {
      if (hide_ && installed_) {
        ShowWindow(icon_.hWnd, SW_HIDE);
      } else {
        channel_.InvokeMethod("residentClose", nullptr);
      }
      return true;
    }
    if (msg == kTray) {
      if (lp == WM_LBUTTONUP) {
        Focus();
      } else if (lp == WM_RBUTTONUP || lp == WM_CONTEXTMENU) {
        GetCursorPos(&point_);
        channel_.InvokeMethod("residentMenu", nullptr);
      }
      return true;
    }
    if (taskbar_created_ && msg == taskbar_created_) {
      Add();
      if (!installed_ && !IsWindowVisible(icon_.hWnd)) Focus();
      return true;
    }
    if (msg == kNetwork ||
        (msg == WM_POWERBROADCAST &&
         (wp == PBT_APMRESUMEAUTOMATIC || wp == PBT_APMRESUMESUSPEND))) {
      channel_.InvokeMethod("residentWake", nullptr);
    }
    return false;
  }

  void Focus() {
    if (IsIconic(icon_.hWnd)) ShowWindow(icon_.hWnd, SW_RESTORE);
    ShowWindow(icon_.hWnd, SW_SHOW);
    SetForegroundWindow(icon_.hWnd);
  }

  int ShowMenu(const flutter::EncodableValue* data) {
    if (!data) return 0;
    const auto* items = std::get_if<flutter::EncodableList>(data);
    if (!items) return 0;
    HMENU menu = BuildMenu(*items);
    if (!menu) return 0;
    SetForegroundWindow(icon_.hWnd);
    const int action = TrackPopupMenuEx(
        menu, TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON,
        point_.x, point_.y, icon_.hWnd, nullptr);
    PostMessageW(icon_.hWnd, WM_NULL, 0, 0);
    DestroyMenu(menu);
    return action;
  }

 private:
  static constexpr UINT kTray = WM_APP + 61;
  static constexpr UINT kNetwork = WM_APP + 62;
  flutter::MethodChannel<flutter::EncodableValue> channel_;
  NOTIFYICONDATAW icon_{};
  POINT point_{};
  HANDLE notification_ = nullptr;
  UINT taskbar_created_ = 0;
  static constexpr int kShortcut = 301;
  bool shortcut_ = false;
  bool hide_ = false;
  bool installed_ = false;
  bool closing_ = false;

  static void CALLBACK AddressChanged(void* context,
                                      PMIB_UNICASTIPADDRESS_ROW,
                                      MIB_NOTIFICATION_TYPE) {
    PostMessageW(static_cast<HWND>(context), kNetwork, 0, 0);
  }

  void Add() { installed_ = Shell_NotifyIconW(NIM_ADD, &icon_) != FALSE; }

  static std::wstring Label(const std::string& utf8) {
    const int length = static_cast<int>(utf8.size());
    const int size = MultiByteToWideChar(CP_UTF8, 0, utf8.data(), length,
                                         nullptr, 0);
    std::wstring wide(size, L'\0');
    if (size > 0) {
      MultiByteToWideChar(CP_UTF8, 0, utf8.data(), length, wide.data(), size);
    }
    return wide;
  }

  static HMENU BuildMenu(const flutter::EncodableList& items) {
    HMENU menu = CreatePopupMenu();
    if (!menu) return nullptr;
    for (const auto& value : items) {
      const auto* item = std::get_if<flutter::EncodableList>(&value);
      if (!item) continue;
      if (item->empty()) {
        AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
        continue;
      }
      if (item->size() < 3) continue;
      const auto* caption = std::get_if<std::string>(&item->at(0));
      const auto* id = std::get_if<int32_t>(&item->at(1));
      const auto* checked = std::get_if<bool>(&item->at(2));
      if (!caption || !id || !checked) continue;
      UINT flags = MF_STRING | (*checked ? MF_CHECKED : MF_UNCHECKED);
      UINT_PTR action = static_cast<UINT_PTR>(*id);
      if (item->size() > 3) {
        const auto* sub = std::get_if<flutter::EncodableList>(&item->at(3));
        if (sub && !sub->empty()) {
          HMENU child = BuildMenu(*sub);
          if (child) {
            action = reinterpret_cast<UINT_PTR>(child);
            flags |= MF_POPUP;
          }
        }
      }
      if (action == 0) flags |= MF_GRAYED;
      AppendMenuW(menu, flags, action, Label(*caption).c_str());
    }
    return menu;
  }
};

#endif
