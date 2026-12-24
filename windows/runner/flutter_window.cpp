#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <optional>
#include <string>
#include <utility>

#include <shellapi.h>

#include "flutter/generated_plugin_registrant.h"

namespace {

// Closes Ember when it does not answer the request to quit.
constexpr UINT_PTR kQuitTimer = 1;
constexpr UINT kQuitTimeout = 5000;

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project, bool hidden,
                             const char* action)
    : project_(project),
      hidden_(hidden),
      waiting_action_(action ? action : "") {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  maximize_ = desk::RestorePlacement(GetHandle());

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

  channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "app.hub.personal/window",
      &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    HandleCall(call, std::move(result));
  });
  tray_.SetActionHandler([this](const std::string& action) {
    ComeForward();
    SendAction(action);
  });

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    if (!hidden_) {
      ComeForward();
    }
  });
  UpdateTray();
  desk::SetJumpList();

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::ComeForward() {
  HWND window = GetHandle();
  if (!window) {
    return;
  }
  hidden_ = false;
  int how = SW_SHOW;
  if (::IsIconic(window)) {
    how = SW_RESTORE;
  } else if (maximize_) {
    how = SW_SHOWMAXIMIZED;
  }
  maximize_ = false;
  ::ShowWindow(window, how);
  ::SetForegroundWindow(window);
  UpdateTray();
}

void FlutterWindow::SendAction(const std::string& action) {
  if (!takes_actions_) {
    waiting_action_ = action;
  } else if (channel_) {
    channel_->InvokeMethod("trayAction",
                           std::make_unique<flutter::EncodableValue>(action));
  }
}

void FlutterWindow::Quit() {
  HWND window = GetHandle();
  if (!window || quitting_) {
    return;
  }
  quitting_ = true;
  ::SetTimer(window, kQuitTimer, kQuitTimeout, nullptr);
  ::PostMessage(window, WM_CLOSE, 0, 0);
}

void FlutterWindow::UpdateTray() {
  if (close_to_tray_ || hidden_) {
    if (!tray_.shown()) {
      tray_.Add(GetHandle());
    }
  } else {
    tray_.Remove();
  }
}

void FlutterWindow::HandleCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const std::string& name = call.method_name();
  if (name == "show") {
    ComeForward();
    result->Success();
  } else if (name == "takeAction") {
    // The app has its first page and can open things from now on.
    takes_actions_ = true;
    if (waiting_action_.empty()) {
      result->Success();
    } else {
      result->Success(flutter::EncodableValue(waiting_action_));
      waiting_action_.clear();
    }
  } else if (name == "closeToTray") {
    const bool* on =
        call.arguments() ? std::get_if<bool>(call.arguments()) : nullptr;
    close_to_tray_ = on && *on;
    UpdateTray();
    result->Success();
  } else if (name == "startup") {
    result->Success(
        flutter::EncodableValue(static_cast<int>(desk::GetStartup())));
  } else if (name == "setStartup") {
    const int32_t* to =
        call.arguments() ? std::get_if<int32_t>(call.arguments()) : nullptr;
    const bool done = to && *to >= 0 && *to <= 2 &&
                      desk::SetStartup(static_cast<desk::Startup>(*to));
    result->Success(flutter::EncodableValue(done));
  } else {
    result->NotImplemented();
  }
}

void FlutterWindow::OnDestroy() {
  tray_.SetActionHandler(nullptr);
  tray_.Remove();
  channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Windows forgets the icons when the taskbar restarts, and at sign-in Ember
  // may be there before it.
  static const UINT taskbar_created = ::RegisterWindowMessage(L"TaskbarCreated");
  if (message == taskbar_created) {
    tray_.Remove();
    UpdateTray();
    return 0;
  }
  if (message == desk::CommandMessage()) {
    if (wparam == desk::kQuit) {
      Quit();
    } else {
      ComeForward();
      if (const char* action = desk::ActionOf(wparam)) {
        SendAction(action);
      }
    }
    return 0;
  }

  // Before Flutter, which takes the closing of the window as the end of Ember.
  switch (message) {
    case desk::TrayIcon::kMessage:
      if (lparam == WM_LBUTTONUP || lparam == NIN_BALLOONUSERCLICK) {
        ComeForward();
      } else if (lparam == WM_RBUTTONUP) {
        const int picked = tray_.ShowMenu(hwnd);
        if (picked == static_cast<int>(desk::kShow)) {
          ComeForward();
        } else if (picked == static_cast<int>(desk::kQuit)) {
          Quit();
        }
      }
      return 0;
    case WM_CLOSE:
      desk::SavePlacement(hwnd);
      if (close_to_tray_ && !quitting_) {
        UpdateTray();
        // Without an icon there would be no way back to it.
        if (tray_.shown()) {
          hidden_ = true;
          ::ShowWindow(hwnd, SW_HIDE);
          tray_.ExplainOnce();
          return 0;
        }
      }
      break;
    case WM_EXITSIZEMOVE:
      desk::SavePlacement(hwnd);
      break;
    case WM_ENDSESSION:
      if (wparam) {
        desk::SavePlacement(hwnd);
      }
      break;
    case WM_TIMER:
      if (wparam == kQuitTimer) {
        ::DestroyWindow(hwnd);
        return 0;
      }
      break;
  }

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
