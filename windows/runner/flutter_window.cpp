#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <optional>

#include "flutter/generated_plugin_registrant.h"
#include "resource.h"

namespace {

constexpr UINT kTrayMessage = WM_APP + 1;
constexpr UINT kRedrawMessage = WM_APP + 2;
constexpr UINT kTrayShow = 1;
constexpr UINT kTrayQuit = 2;

std::wstring Widen(const std::string& text) {
  if (text.empty()) return std::wstring();
  int length = MultiByteToWideChar(CP_UTF8, 0, text.data(),
                                   static_cast<int>(text.size()), nullptr, 0);
  std::wstring wide(length, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, text.data(), static_cast<int>(text.size()),
                      wide.data(), length);
  return wide;
}

std::string StringArgument(const flutter::EncodableMap& map, const char* key) {
  auto found = map.find(flutter::EncodableValue(key));
  if (found == map.end()) return std::string();
  const auto* text = std::get_if<std::string>(&found->second);
  return text ? *text : std::string();
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  taskbar_created_ = RegisterWindowMessageW(L"TaskbarCreated");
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

  window_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "dev.conest.conest/window",
          &flutter::StandardMethodCodec::GetInstance());
  window_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const std::string& method = call.method_name();
        if (method == "listenForRedraw") {
          const auto* enabled = std::get_if<bool>(call.arguments());
          if (redraw_listener_) {
            // A prior window's queued message cannot request a replacement's
            // frame, even when both use the same runner HWND.
            redraw_pending_ = redraw_posted_ = false;
          }
          redraw_listener_ = enabled && *enabled;
          result->Success(flutter::EncodableValue(++redraw_generation_));
#ifdef CONEST_WAKE_DIAGNOSTICS
        } else if (method == "enableWakeTrace") {
          if (trace_requested_ && redraw_listener_ && !trace_) {
            trace_ = WakeTrace::Start();
          }
          result->Success();
        } else if (method == "wakeDart" || method == "wakeFrame") {
          const auto* ticket = std::get_if<int64_t>(call.arguments());
          const auto* ticket32 = std::get_if<int32_t>(call.arguments());
          if (trace_ && redraw_listener_ && trace_generation_ == redraw_generation_ &&
              ((ticket && *ticket == trace_generation_) ||
               (ticket32 && *ticket32 == trace_generation_))) {
            trace_->Dart(method == "wakeFrame");
          }
          result->Success();
#endif
        } else if (method == "setCloseToTray") {
          bool enabled = false;
          std::wstring tooltip = L"Conest";
          if (const auto* map =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            auto found = map->find(flutter::EncodableValue("enabled"));
            if (found != map->end()) {
              if (const auto* value = std::get_if<bool>(&found->second)) {
                enabled = *value;
              }
            }
            const std::string show = StringArgument(*map, "show");
            const std::string quit = StringArgument(*map, "quit");
            const std::string tip = StringArgument(*map, "tooltip");
            if (!show.empty()) tray_show_label_ = Widen(show);
            if (!quit.empty()) tray_quit_label_ = Widen(quit);
            if (!tip.empty()) tooltip = Widen(tip);
          }
          SetTray(enabled, tooltip);
          result->Success(flutter::EncodableValue(tray_added_));
        } else if (method == "show") {
          ShowFromTray();
          result->Success();
        } else if (method == "notify") {
          const auto* map =
              std::get_if<flutter::EncodableMap>(call.arguments());
          if (map == nullptr) {
            result->Error("bad_arguments", "A map is required.");
            return;
          }
          const auto silent_value = map->find(flutter::EncodableValue("silent"));
          const bool silent =
              silent_value != map->end() &&
              std::holds_alternative<bool>(silent_value->second) &&
              std::get<bool>(silent_value->second);
          if (!Notify(StringArgument(*map, "chat"),
                      Widen(StringArgument(*map, "title")),
                      Widen(StringArgument(*map, "body")), silent)) {
            result->Error("no_tray", "No tray icon to notify from.");
            return;
          }
          result->Success();
        } else if (method == "dismissNotification") {
          const auto* chat = std::get_if<std::string>(call.arguments());
          if (chat != nullptr && *chat == notified_chat_ && tray_added_) {
            tray_icon_.uFlags = NIF_INFO;
            tray_icon_.szInfo[0] = L'\0';
            tray_icon_.szInfoTitle[0] = L'\0';
#ifdef CONEST_WAKE_DIAGNOSTICS
            WakeTrace::Step tray(trace_, WakeTrace::Phase::tray);
#endif
            Shell_NotifyIconW(NIM_MODIFY, &tray_icon_);
            notified_chat_.clear();
          }
          result->Success();
        } else if (method == "quit") {
          SetTray(false, L"");
          result->Success();
          PostMessage(GetHandle(), WM_CLOSE, 0, 0);
        } else {
          result->NotImplemented();
        }
      });

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    if (!start_hidden_) this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

#ifdef CONEST_WAKE_DIAGNOSTICS
void FlutterWindow::WakePing() {
  HWND window = GetHandle();
  if (!trace_ || !window) return;
  const auto visible = !IsWindowVisible(window) ? WakeTrace::Visibility::hidden
      : IsIconic(window) ? WakeTrace::Visibility::minimized
                         : WakeTrace::Visibility::visible;
  if (trace_->Pump(visible) && redraw_listener_ && window_channel_) {
    trace_generation_ = redraw_generation_;
    window_channel_->InvokeMethod(
        "wakeProbe", std::make_unique<flutter::EncodableValue>(trace_generation_));
  }
}

#endif
void FlutterWindow::SetTray(bool enabled, const std::wstring& tooltip) {
#ifdef CONEST_WAKE_DIAGNOSTICS
  WakeTrace::Step tray(trace_, WakeTrace::Phase::tray);
#endif
  CancelTrayRetry();
  tray_wanted_ = enabled;
  notified_chat_.clear();
  close_to_tray_ = false;
  if (tray_added_) {
    Shell_NotifyIconW(NIM_DELETE, &tray_icon_);
    tray_added_ = false;
  }
  if (!enabled) return;
  tray_tooltip_ = tooltip;
  InstallTrayIcon(false);
  // Dart falls back to a normal window after failed initial setup.
  tray_wanted_ = tray_added_;
}

void FlutterWindow::CancelTrayRetry() {
  if (tray_retry_) {
    KillTimer(tray_icon_.hWnd, tray_retry_);
    tray_retry_ = 0;
  }
}

void FlutterWindow::InstallTrayIcon(bool restoring) {
#ifdef CONEST_WAKE_DIAGNOSTICS
  WakeTrace::Step tray(trace_, WakeTrace::Phase::tray);
#endif
  // Notify mutates uFlags and the balloon text. Never replay a notification
  // when Explorer recreates the taskbar.
  tray_icon_ = {};
  tray_icon_.cbSize = sizeof(tray_icon_);
  tray_icon_.hWnd = GetHandle();
  tray_icon_.uID = 1;
  tray_icon_.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
  tray_icon_.uCallbackMessage = kTrayMessage;
  tray_icon_.hIcon =
      LoadIcon(GetModuleHandle(nullptr), MAKEINTRESOURCE(IDI_APP_ICON));
  wcsncpy_s(tray_icon_.szTip, tray_tooltip_.c_str(), _TRUNCATE);
  tray_added_ = Shell_NotifyIconW(NIM_ADD, &tray_icon_) == TRUE;
  if (!tray_added_ && restoring) {
    // A repeated TaskbarCreated may find our icon already present.
    tray_added_ = Shell_NotifyIconW(NIM_MODIFY, &tray_icon_) == TRUE;
  }
  // Closing hides the window only when the tray icon is there to bring it
  // back.
  close_to_tray_ = tray_added_;
}

bool FlutterWindow::Notify(const std::string& chat, const std::wstring& title,
                           const std::wstring& body, bool silent) {
#ifdef CONEST_WAKE_DIAGNOSTICS
  WakeTrace::Step tray(trace_, WakeTrace::Phase::tray);
#endif
  if (!tray_added_) return false;
  tray_icon_.uFlags = NIF_INFO;
  // Quiet hours: shown without the notification sound.
  tray_icon_.dwInfoFlags =
      NIIF_USER | NIIF_LARGE_ICON | (silent ? NIIF_NOSOUND : 0);
  tray_icon_.hBalloonIcon =
      LoadIcon(GetModuleHandle(nullptr), MAKEINTRESOURCE(IDI_APP_ICON));
  wcsncpy_s(tray_icon_.szInfoTitle, title.c_str(), _TRUNCATE);
  wcsncpy_s(tray_icon_.szInfo, body.empty() ? L" " : body.c_str(), _TRUNCATE);
  notified_chat_ = chat;
  return Shell_NotifyIconW(NIM_MODIFY, &tray_icon_) == TRUE;
}

// Only queue work from power/visibility messages. Flutter handles WM_SIZE
// synchronously and may still be waiting for its raster thread here.
void FlutterWindow::RequestRedraw() {
  if (!flutter_controller_ || !GetHandle()) return;
  redraw_pending_ = true;
  if (!redraw_posted_) {
    redraw_posted_ = PostMessage(GetHandle(), kRedrawMessage,
                                 ++redraw_ticket_, 0) != FALSE;
  }
}

void FlutterWindow::RedrawIfVisible() {
  redraw_posted_ = false;
  HWND window = GetHandle();
  if (!redraw_pending_ || !flutter_controller_ || !window ||
      !IsWindowVisible(window) || IsIconic(window)) {
    return;
  }
  HWND child = flutter_controller_->view()->GetNativeWindow();
  RECT area{};
  if (!IsWindowVisible(child) || !GetClientRect(child, &area) ||
      area.right <= area.left || area.bottom <= area.top) {
    return;
  }
  redraw_pending_ = false;
  if (redraw_listener_ && window_channel_) {
    // Flutter 3.41 skips ForceRedraw (including child WM_PAINT) during
    // incomplete resize. Let the active Dart window request one frame.
    window_channel_->InvokeMethod(
        "redraw", std::make_unique<flutter::EncodableValue>(redraw_generation_));
  } else {
    // Setup screens and the first frame have no Dart listener yet.
    InvalidateRect(child, nullptr, FALSE);
  }
}

void FlutterWindow::ShowFromTray() {
#ifdef CONEST_WAKE_DIAGNOSTICS
  WakeTrace::Step show_step(trace_, WakeTrace::Phase::show);
#endif
  HWND window = GetHandle();
  ShowWindow(window, IsIconic(window) ? SW_RESTORE : SW_SHOW);
  SetForegroundWindow(window);
  RequestRedraw();
}

void FlutterWindow::ShowTrayMenu() {
#ifdef CONEST_WAKE_DIAGNOSTICS
  WakeTrace::Step menu_step(trace_, WakeTrace::Phase::menu);
#endif
  HMENU menu = CreatePopupMenu();
  if (menu == nullptr) return;
  AppendMenuW(menu, MF_STRING, kTrayShow, tray_show_label_.c_str());
  AppendMenuW(menu, MF_STRING, kTrayQuit, tray_quit_label_.c_str());
  POINT point;
  GetCursorPos(&point);
  // The menu closes when clicking elsewhere only if the window is in front.
  SetForegroundWindow(GetHandle());
  UINT chosen = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_NONOTIFY, point.x,
                               point.y, 0, GetHandle(), nullptr);
  DestroyMenu(menu);
  if (chosen == kTrayShow) {
    ShowFromTray();
  } else if (chosen == kTrayQuit) {
    // Dart saves and stops first, then asks for quit.
    if (window_channel_) {
      window_channel_->InvokeMethod("quitRequested", nullptr);
    } else {
      PostMessage(GetHandle(), WM_CLOSE, 0, 0);
    }
  }
}

void FlutterWindow::OnDestroy() {
#ifdef CONEST_WAKE_DIAGNOSTICS
  if (trace_) trace_->Stop();
#endif
  redraw_listener_ = redraw_pending_ = redraw_posted_ = false;
  taskbar_created_ = 0;
  SetTray(false, L"");
  window_channel_ = nullptr;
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
#ifdef CONEST_WAKE_DIAGNOSTICS
    WakeTrace::Step plugins(trace_, WakeTrace::Phase::plugins);
#endif
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  if (taskbar_created_ && message == taskbar_created_ && tray_wanted_) {
    CancelTrayRetry();
    close_to_tray_ = false;
    notified_chat_.clear();
    InstallTrayIcon(true);
    if (!tray_added_) {
      // Explorer can still be initializing. Retry once, preserving the
      // user's hidden window and explicit Show even if the shell stays down.
      tray_retry_ = SetTimer(hwnd, ++tray_turn_, 1000, nullptr);
    }
    return 0;
  }

  switch (message) {
    case WM_TIMER:
      if (tray_retry_ && wparam == tray_retry_) {
        CancelTrayRetry();
        if (tray_wanted_) InstallTrayIcon(true);
        return 0;
      }
      break;
    case WM_POWERBROADCAST:
      if (wparam == PBT_APMRESUMEAUTOMATIC || wparam == PBT_APMRESUMESUSPEND) {
#ifdef CONEST_WAKE_DIAGNOSTICS
#ifdef CONEST_WAKE_SMOKE_TARGET
        if (trace_) {
          trace_->SyntheticResume();
          if (lparam == 0xC057) Sleep(8000);
        }
#endif
#endif
        RequestRedraw();
        return TRUE;
      }
      break;
    case WM_SHOWWINDOW:
      if (!wparam) {
        redraw_pending_ = true;
      } else if (redraw_pending_) {
        RequestRedraw();
      }
      break;
    case WM_SIZE:
      if (wparam == SIZE_MINIMIZED) {
        redraw_pending_ = true;
      } else if (redraw_pending_ &&
                 (wparam == SIZE_RESTORED || wparam == SIZE_MAXIMIZED)) {
        RequestRedraw();
      }
      break;
    case kRedrawMessage:
      if (redraw_posted_ && wparam == redraw_ticket_ && hwnd == GetHandle()) {
        RedrawIfVisible();
      }
      return 0;
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
    case WM_CLOSE:
      if (close_to_tray_) {
        // Conest keeps running in the tray.
        ShowWindow(hwnd, SW_HIDE);
        return 0;
      }
      break;
    case kTrayMessage:
      switch (LOWORD(lparam)) {
        case WM_LBUTTONUP:
        case WM_LBUTTONDBLCLK:
          ShowFromTray();
          return 0;
        case WM_RBUTTONUP:
        case WM_CONTEXTMENU:
          ShowTrayMenu();
          return 0;
        case NIN_BALLOONUSERCLICK:
          ShowFromTray();
          if (window_channel_ && !notified_chat_.empty()) {
            window_channel_->InvokeMethod(
                "notificationClicked",
                std::make_unique<flutter::EncodableValue>(notified_chat_));
          }
          return 0;
      }
      return 0;
  }

#ifdef CONEST_WAKE_DIAGNOSTICS
  if (trace_ && (message == WM_SIZE || message == WM_ACTIVATE)) {
    WakeTrace::Step step(trace_, message == WM_SIZE ? WakeTrace::Phase::resize
                                                  : WakeTrace::Phase::focus);
    return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
  }
#endif
  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
